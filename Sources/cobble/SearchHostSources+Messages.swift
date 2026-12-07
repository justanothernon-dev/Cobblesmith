import CobbleMessages
import CobbleSemanticIndex
import Foundation
import SmithCore

extension SearchHostSources {
    // MARK: - Messages (fast SQLite snapshot scan + cursor delta + 3h session slicing)

    /// Streams Conversations from the Permission Host's read-only `chat.db` scan, skipping self-chats and the
    /// Conversations listed in `ml.searchExcludeConversations`, and removes any of them already indexed.
    func planMessages(
        account: String? = nil, indexURL: URL, rebuildFirst: Bool, now: Date
    ) async throws -> SemanticSlicePlan {
        let commitsCursor = account == nil || account?.caseInsensitiveCompare("default") == .orderedSame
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

        // Preflight page 1 so permission/guard blocks throw immediately before streaming begins.
        let scanBase = Self.messageScanArguments(cursor: storedCursor, windowStart: rewinds.values.min() ?? windowStart)
        let firstPage = try await run(scanBase)
        let collectedIDs = ConversationIDTracker()
        let emptiedIDs = ConversationIDTracker()
        let activeClosure: (@Sendable () -> Set<String>?)? = cursorDate == nil
            ? { @Sendable in collectedIDs.snapshot() } : nil

        return SemanticSlicePlan(
            streamPages: { consume in
                try await self.streamMessagePages(firstPage, arguments: scanBase, consume: consume) { entry in
                    guard let id = entry["id"]?.text else { return [] }
                    if entry["isSelfChat"] == .bool(true)
                        || MessagesConversationExclusion.matches(id, patterns: exclusions) {
                        excludedIDs.insert(id)
                        return []
                    }
                    collectedIDs.insert(id)
                    let start = replacementStart(id)
                    let lines = Self.extractScannedLines(entry).filter { $0.timestamp >= start }
                    let docs = SemanticDocumentChunker.chunkConversation(
                        sourceID: id, title: entry["title"]?.text, messages: lines
                    )
                    if docs.isEmpty, cursorDate != nil { emptiedIDs.insert(id) }
                    return docs
                }
            },
            activeSourceIDs: activeClosure,
            replaceWindowStart: replacementStart,
            commitMetadata: { commitsCursor ? ["cursor:messages": nextCursor] : [:] },
            removeSourceIDs: { excludedIDs.snapshot() },
            emptyWindowSourceIDs: { emptiedIDs.snapshot() }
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
        consume: SemanticSlicePlan.PageConsumer,
        documents: @Sendable (JSONValue) -> [SemanticSourceDocument]
    ) async throws {
        var currentPage: HostPage? = firstPage
        while let page = currentPage {
            var chunkDocs: [SemanticSourceDocument] = []
            for entry in page.results {
                chunkDocs += documents(entry)
                if chunkDocs.count >= 256 {
                    try await consume(chunkDocs)
                    chunkDocs.removeAll(keepingCapacity: true)
                }
            }
            if !chunkDocs.isEmpty { try await consume(chunkDocs) }
            if let next = page.nextCursor {
                currentPage = try await run(arguments + ["--after", next])
            } else {
                currentPage = nil
            }
        }
    }

    private static func extractScannedLines(_ entry: JSONValue) -> [SemanticMessageLine] {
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

private final class ConversationIDTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<String> = []

    func insert(_ id: String) {
        lock.withLock { _ = ids.insert(id) }
    }

    func snapshot() -> Set<String> {
        lock.withLock { ids }
    }
}
