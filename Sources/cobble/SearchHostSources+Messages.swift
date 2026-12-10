import CobbleMessages
import CobbleSemanticIndex
import Foundation
import SmithCore

extension SearchHostSources {
    // MARK: - Messages (byte-budgeted SQLite snapshot scan + cursor delta + 3h session slicing)

    /// Streams Conversations from the Permission Host's read-only `chat.db` scan, skipping self-chats and the
    /// Conversations listed in `ml.searchExcludeConversations`, and removes any of them already indexed.
    func planMessages(indexURL: URL, rebuildFirst: Bool, now: Date) async throws -> SemanticSlicePlan {
        let storedCursor = rebuildFirst ? nil : try SemanticIndexDatabase.readMetaValue("cursor:messages", at: indexURL)
        let nextCursor = Self.isoString(epochSeconds: Int64(now.addingTimeInterval(-60).timeIntervalSince1970))
        let cursorDate = storedCursor.flatMap(Self.parseDate)
        let windowStart = cursorDate.map {
            Int64($0.timeIntervalSince1970) - SemanticDocumentChunker.defaultPauseSeconds
        }
        let rewinds = try windowStart.map { cutoff in
            try SemanticIndexDatabase.messageReplacementStarts(overlapping: cutoff, at: indexURL)
        } ?? [:]
        let replacementStart: SemanticSlicePlan.ReplacementStart = { rewinds[$0] ?? windowStart ?? Int64.min }
        let exclusions = try SearchSettings.excludedConversations()
        let excludedIDs = try Self.initialExcludedIDs(
            patterns: exclusions, rebuildFirst: rebuildFirst, indexURL: indexURL
        )
        let scanBase = Self.messageScanArguments(cursor: storedCursor, windowStart: rewinds.values.min() ?? windowStart)
        let firstPage = try await run(scanBase)
        let state = MessagesPlanState(
            cursorDate: cursorDate, exclusions: exclusions, excludedIDs: excludedIDs,
            replacementStart: replacementStart, initiallyDegraded: firstPage.warnings?.isEmpty == false
        )
        let activeClosure: (@Sendable () -> Set<String>?)? = cursorDate == nil
            ? { @Sendable in state.activeIDsIfComplete() } : nil

        return SemanticSlicePlan(
            streamPages: { consume in
                try await self.streamMessagePages(firstPage, arguments: scanBase, state: state, consume: consume)
            },
            activeSourceIDs: activeClosure,
            replaceWindowStart: replacementStart,
            commitMetadata: { ["cursor:messages": nextCursor] },
            removeSourceIDs: { excludedIDs.snapshot() },
            emptyWindowSourceIDs: { state.emptiedSnapshot() }
        )
    }

    private static func initialExcludedIDs(
        patterns: [String], rebuildFirst: Bool, indexURL: URL
    ) throws -> ConversationIDTracker {
        let tracker = ConversationIDTracker()
        guard !rebuildFirst, !patterns.isEmpty else { return tracker }
        let indexed = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: .messages, at: indexURL).keys
        for id in indexed where MessagesConversationExclusion.matches(id, patterns: patterns) { tracker.insert(id) }
        return tracker
    }

    private static func messageScanArguments(cursor: String?, windowStart: Int64?) -> [String] {
        let base = ["messages", "index-scan", "--limit", "400"]
        guard let cursor, let windowStart else { return base }
        return base + ["--since", cursor, "--window-start", Self.isoString(epochSeconds: windowStart)]
    }

    private func streamMessagePages(
        _ firstPage: HostPage,
        arguments: [String],
        state: MessagesPlanState,
        consume: SemanticSlicePlan.PageConsumer
    ) async throws {
        var currentPage: HostPage? = firstPage
        var assembler = PartialConversationAssembler()
        var chunkDocs: [SemanticSourceDocument] = []

        while let page = currentPage {
            if page.warnings?.isEmpty == false { state.markDegraded() }
            for entry in page.results {
                for completed in assembler.ingest(entry) {
                    chunkDocs += state.chunk(completed)
                    if chunkDocs.count >= 256 {
                        try await consume(chunkDocs)
                        chunkDocs.removeAll(keepingCapacity: true)
                    }
                }
            }
            if !chunkDocs.isEmpty {
                try await consume(chunkDocs)
                chunkDocs.removeAll(keepingCapacity: true)
            }
            currentPage = try await page.nextCursor.asyncMap { try await self.run(arguments + ["--after", $0]) }
        }
        if let leftover = assembler.finish() { chunkDocs += state.chunk(leftover) }
        if !chunkDocs.isEmpty { try await consume(chunkDocs) }
    }

    fileprivate static func extractScannedLines(_ entry: JSONValue) -> [SemanticMessageLine] {
        (entry["lines"]?.items ?? []).compactMap { raw in
            guard let text = raw["text"]?.text, !text.isEmpty else { return nil }
            let stamp: Int64 = switch raw["timestamp"] {
            case let .int(val)?: Int64(val)
            case let .double(val)?: Int64(val)
            default: 0
            }
            return SemanticMessageLine(speaker: raw["speaker"]?.text ?? "", text: text, timestamp: stamp)
        }
    }
}

private struct AssembledConversation {
    let id: String
    let title: String?
    let isSelfChat: Bool
    var lines: [SemanticMessageLine]
}

private struct PartialConversationAssembler {
    private var pending: AssembledConversation?

    mutating func ingest(_ entry: JSONValue) -> [AssembledConversation] {
        guard let id = entry["id"]?.text else { return [] }
        let entryLines = SearchHostSources.extractScannedLines(entry)
        let partial = entry["isPartial"] == .bool(true)
        if var existing = pending, existing.id == id {
            existing.lines += entryLines
            pending = partial ? existing : nil
            return partial ? [] : [existing]
        }
        var completed: [AssembledConversation] = []
        if let leftover = pending {
            pending = nil
            completed.append(leftover)
        }
        let assembled = AssembledConversation(
            id: id, title: entry["title"]?.text,
            isSelfChat: entry["isSelfChat"] == .bool(true), lines: entryLines
        )
        if partial {
            pending = assembled
        } else {
            completed.append(assembled)
        }
        return completed
    }

    mutating func finish() -> AssembledConversation? {
        defer { pending = nil }
        return pending
    }
}

private final class MessagesPlanState: @unchecked Sendable {
    private let cursorDate: Date?
    private let exclusions: [String]
    private let excludedIDs: ConversationIDTracker
    private let replacementStart: SemanticSlicePlan.ReplacementStart
    private let collectedIDs = ConversationIDTracker()
    private let emptiedIDs = ConversationIDTracker()
    private let lock = NSLock()
    private var degraded: Bool

    init(
        cursorDate: Date?,
        exclusions: [String],
        excludedIDs: ConversationIDTracker,
        replacementStart: @escaping SemanticSlicePlan.ReplacementStart,
        initiallyDegraded: Bool
    ) {
        self.cursorDate = cursorDate
        self.exclusions = exclusions
        self.excludedIDs = excludedIDs
        self.replacementStart = replacementStart
        self.degraded = initiallyDegraded
    }

    func markDegraded() { lock.withLock { degraded = true } }
    func emptiedSnapshot() -> Set<String> { lock.withLock { degraded } ? [] : emptiedIDs.snapshot() }
    func activeIDsIfComplete() -> Set<String>? { lock.withLock { degraded } ? nil : collectedIDs.snapshot() }

    func chunk(_ assembled: AssembledConversation) -> [SemanticSourceDocument] {
        if assembled.isSelfChat || MessagesConversationExclusion.matches(assembled.id, patterns: exclusions) {
            excludedIDs.insert(assembled.id)
            return []
        }
        let start = replacementStart(assembled.id)
        let lines = assembled.lines.filter { $0.timestamp >= start }
        let docs = SemanticDocumentChunker.chunkConversation(
            sourceID: assembled.id, title: assembled.title, messages: lines
        )
        if docs.isEmpty {
            if cursorDate != nil { emptiedIDs.insert(assembled.id) }
        } else {
            collectedIDs.insert(assembled.id)
        }
        return docs
    }
}

private final class ConversationIDTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<String> = []
    func insert(_ id: String) { lock.withLock { _ = ids.insert(id) } }
    func snapshot() -> Set<String> { lock.withLock { ids } }
}

private extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async throws -> T) async throws -> T? {
        guard let value = self else { return nil }
        return try await transform(value)
    }
}
