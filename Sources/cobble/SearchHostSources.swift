import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract

/// Reads the Semantic Index's source records, and single items or time slices for live results, through one
/// `PermissionHostClient`. Plaintext read here is embedded and dropped.
struct SearchHostSources: Sendable {
    static let conversationPageSize = 100
    static let previewMaxSize = 512

    let send: @Sendable ([String]) async throws -> PermissionHostOneShotResult
    private let memoList = MemoListCache()

    init() {
        let client = PermissionHostClient()
        let callerCwd = FileManager.default.currentDirectoryPath
        self.init { arguments in
            try await client.sendOneShot(PermissionHostWireRequest(
                kind: .oneShot, lane: .concurrent, buildCommit: SmithCore.buildCommit, callerCwd: callerCwd,
                callerInteractiveTTY: false, arguments: arguments
            ))
        }
    }

    init(send: @escaping @Sendable ([String]) async throws -> PermissionHostOneShotResult) {
        self.send = send
    }

    struct HostPage: Decodable, Sendable {
        let results: [JSONValue]
        let nextCursor: String?
        let warnings: [String]?
        let calendarsSkipped: [JSONValue]?
    }

    /// Reads one ranked candidate live through the Permission Host, returning only matching Turns for a
    /// dated Conversation slice.
    func hydrate(_ candidate: SemanticHydrationCandidate) async throws -> SemanticHydrationOutcome {
        let arguments: [String]
        let isCalendar: Bool
        switch candidate.domain {
        case .messages:
            return try await hydrateConversation(candidate)
        case .memos:
            return try await hydrateMemo(candidate)
        case .photos:
            arguments = ["photos", "get", candidate.sourceID, "--compact"]
            isCalendar = false
        case .calendar:
            arguments = ["calendar", "get", candidate.sourceID]
            isCalendar = true
        case .reminders:
            arguments = ["reminders", "get", candidate.sourceID]
            isCalendar = false
        }
        do {
            guard let item = try await run(arguments).results.first else { return .notFound }
            return .found(isCalendar ? Self.compactEvent(item) : item)
        } catch let error as SmithError where Self.isNotFound(error) {
            return .notFound
        }
    }

    private static let compactEventKeys: Set<String> = [
        "id", "title", "start", "end", "allDay", "calendar", "source", "location", "isRecurring"
    ]

    private static func compactEvent(_ event: JSONValue) -> JSONValue {
        guard case let .object(fields) = event else { return event }
        return .object(fields.filter { compactEventKeys.contains($0.key) })
    }

    /// Most history pages one sliced hydration follows looking for a live Message before reporting unavailable.
    static let maxSlicePages = 20

    private func hydrateConversation(_ candidate: SemanticHydrationCandidate) async throws -> SemanticHydrationOutcome {
        guard let start = candidate.spanStart, let end = candidate.spanEnd else {
            return try await hydrateConversationPage(["messages", "get", candidate.sourceID]).outcome
        }
        // The indexed span is whole seconds; `--before` is exclusive, so the end second stays inside.
        let window = ["--since", Self.isoString(epochSeconds: start),
                      "--before", Self.isoString(epochSeconds: max(start, end) + 1)]
        var cursor: String?
        for _ in 0..<Self.maxSlicePages {
            let page = try await hydrateConversationPage(
                ["messages", "get", candidate.sourceID] + window + (cursor.map { ["--cursor", $0] } ?? [])
            )
            guard case let .found(item) = page.outcome else { return page.outcome }
            if !Self.hasNoActiveMessages(in: item["turns"]?.items ?? []) { return page.outcome }
            // Every Message on this page was retracted; an older page in the span may still hold a live one.
            guard let next = page.nextCursor else { return .emptySlice }
            guard next != cursor else { return .unavailable }
            cursor = next
        }
        return .unavailable
    }

    private func hydrateConversationPage(
        _ arguments: [String]
    ) async throws -> (outcome: SemanticHydrationOutcome, nextCursor: String?) {
        do {
            let page = try await run(arguments)
            guard let item = page.results.first else { return (.notFound, nil) }
            if let error = item["error"], error != .null { return (.unavailable, nil) }
            return (.found(item), page.nextCursor)
        } catch let error as SmithError where Self.isNotFound(error) {
            return (.notFound, nil)
        }
    }

    private static func hasNoActiveMessages(in turns: [JSONValue]) -> Bool {
        let messages = turns.flatMap { $0["messages"]?.items ?? [] }
        return !messages.contains { $0["isDeleted"] != .bool(true) }
    }

    private func hydrateMemo(_ candidate: SemanticHydrationCandidate) async throws -> SemanticHydrationOutcome {
        let memos = try await memoList.items { try await run(["memos", "list", "--all"]).results }
        return memos[candidate.sourceID].map(SemanticHydrationOutcome.found) ?? .notFound
    }

    private static func isNotFound(_ error: SmithError) -> Bool {
        if error.exitCode == .notFound { return true }
        return [
            "not_found", "conversation_not_found", "asset_not_found", "event_not_found", "reminder_not_found"
        ].contains(error.code)
    }

    func run(_ arguments: [String]) async throws -> HostPage {
        let result = try await send(arguments)
        if let page = try? JSONDecoder().decode(HostPage.self, from: result.stdout) { return page }
        if let reported = SmithError.reported(stdout: result.stdout, exitCode: result.exitCode) {
            throw reported
        }
        throw SmithError(
            code: "search_source_unreadable",
            message: "cobble \(arguments.prefix(2).joined(separator: " ")) returned no readable results.",
            exitCode: .runtimeOrUncertainFailure,
            retrySafe: true
        )
    }

    static func epochSeconds(_ timestamp: String?) -> Int64 {
        guard let timestamp else { return 0 }
        return parseDate(timestamp).map { Int64($0.timeIntervalSince1970) } ?? 0
    }

    static func parseDate(_ raw: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        let formats: [ISO8601DateFormatter.Options] = [
            [.withInternetDateTime, .withFractionalSeconds],
            [.withInternetDateTime],
            [.withFullDate]
        ]
        for options in formats {
            formatter.formatOptions = options
            if let date = formatter.date(from: raw) { return date }
        }
        return nil
    }

    static func isoString(epochSeconds: Int64) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(epochSeconds)))
    }
}

// MARK: - Media for opt-in multimodal indexing

extension SearchHostSources {
    static let mediaDomains: [SearchDomainKind] = [.memos, .photos]
    private static let skippableStagingCodes: Set<String> = [
        "voice_memo_icloud_only", "voice_memo_stage_failed", "voice_memo_not_found", "icloud_only", "not_found",
        "photo_export_failed", "asset_not_found",
        "icloud_download_required", "icloud_download_timed_out", "no_exportable_resource"
    ]

    func mediaCandidates(in domain: SearchDomainKind) async throws -> [SemanticMediaCandidate] {
        switch domain {
        case .memos:
            return try await memoMediaCandidates()
        case .photos:
            return try await photoMediaCandidates()
        case .messages, .calendar, .reminders:
            return []
        }
    }

    private func memoMediaCandidates() async throws -> [SemanticMediaCandidate] {
        try await run(["memos", "list", "--all"]).results.compactMap { memo in
            guard let id = memo["id"]?.text, memo["local"] != .bool(false), memo["deleted"] != .bool(true) else {
                return nil
            }
            let date = memo["date"]?.text ?? ""
            let duration: String
            switch memo["durationSeconds"] {
            case let .double(seconds)?: duration = String(seconds)
            case let .int(seconds)?: duration = String(seconds)
            default: duration = ""
            }
            return SemanticMediaCandidate(
                domain: .memos, sourceID: id, updatedAt: Self.epochSeconds(date), modality: .audio,
                fingerprint: "\(id):\(date):\(duration)"
            )
        }
    }

    private func photoMediaCandidates() async throws -> [SemanticMediaCandidate] {
        let base = ["photos", "list", "--limit", "2000", "--media", "image"]
        var candidates: [SemanticMediaCandidate] = []
        var cursor: String?
        while true {
            let args = cursor.map { base + ["--cursor", $0] } ?? base
            let page = try await run(args)
            for asset in page.results {
                guard let id = asset["id"]?.text else { continue }
                let created = asset["creationDate"]?.text ?? ""
                let state = asset["isEdited"] == .bool(true) ? "edited" : "original"
                let adjusted = asset["adjustmentTimestamp"]?.text ?? ""
                let fingerprint = adjusted.isEmpty
                    ? "\(id):\(created):\(state)"
                    : "\(id):\(created):\(state):\(adjusted)"
                candidates.append(SemanticMediaCandidate(
                    domain: .photos, sourceID: id, updatedAt: Self.epochSeconds(created), modality: .image,
                    fingerprint: fingerprint
                ))
            }
            guard let next = page.nextCursor else { break }
            cursor = next
        }
        return candidates
    }

    func stageMedia(_ batch: [SemanticMediaCandidate], in directory: URL) async throws -> [StagedSemanticMedia] {
        var staged: [StagedSemanticMedia] = []
        for item in batch where item.domain == .memos {
            if let file = try await skippingUnstageable({ try await stageMemo(item.sourceID, in: directory) }) {
                staged.append(StagedSemanticMedia(candidate: item, stagedFileURL: file))
            }
        }
        let photos = batch.filter { $0.domain == .photos }
        guard !photos.isEmpty else { return staged }
        let ids = photos.map(\.sourceID)
        let batchFiles = try await skippingUnstageable { try await exportPreviews(ids, to: directory) }
        var files = batchFiles ?? [:]
        if batchFiles == nil {
            for photo in photos {
                let one = try await skippingUnstageable { try await exportPreviews([photo.sourceID], to: directory) }
                files.merge(one ?? [:]) { first, _ in first }
            }
        }
        for photo in photos {
            guard let file = files[photo.sourceID] else { continue }
            staged.append(StagedSemanticMedia(candidate: photo, stagedFileURL: file))
        }
        return staged
    }

    private func stageMemo(_ id: String, in directory: URL) async throws -> URL {
        let reply = try await send(["memos", "stage", "--", id])
        try Self.throwIfFailed(reply)
        let memo = try Transcribe.stagedMemo(fromHostReply: reply.stdout)
        defer { Transcribe.removeStagingDirectory(memo.tempDir) }
        let source = URL(fileURLWithPath: memo.stagedPath)
        let destination = directory.appendingPathComponent("\(UUID().uuidString).\(source.pathExtension)")
        try FileManager.default.moveItem(at: source, to: destination)
        return destination
    }

    private func exportPreviews(_ ids: [String], to directory: URL) async throws -> [String: URL] {
        let reply = try await send(
            ["photos", "export"] + ids
                + ["--out", directory.path, "--variant", "preview", "--max-size", String(Self.previewMaxSize)]
        )
        try Self.throwIfFailed(reply)
        let receipts = (try? JSONDecoder().decode(PhotoExportReply.self, from: reply.stdout).results) ?? []
        return receipts.reduce(into: [:]) { files, receipt in
            guard let path = receipt.files.first?.path else { return }
            if receipt.degraded == true {
                try? FileManager.default.removeItem(atPath: path)
                return
            }
            files[receipt.id] = URL(fileURLWithPath: path)
        }
    }

    private func skippingUnstageable<T>(_ body: () async throws -> T) async throws -> T? {
        do {
            return try await body()
        } catch let error as SmithError where Self.skippableStagingCodes.contains(error.code) {
            return nil
        }
    }

    static func throwIfFailed(_ reply: PermissionHostOneShotResult) throws {
        guard reply.exitCode != 0 else { return }
        if let reported = SmithError.reported(stdout: reply.stdout, exitCode: reply.exitCode) {
            throw reported
        }
        throw SmithError(
            code: "media_staging_failed",
            message: "The Permission Host could not copy a media item for embedding.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}

private struct PhotoExportReply: Decodable {
    struct File: Decodable { let path: String }
    struct Receipt: Decodable { let id: String; let degraded: Bool?; let files: [File] }
    let results: [Receipt]
}

actor MemoListCache {
    private var cached: [String: JSONValue]?

    func items(load: () async throws -> [JSONValue]) async throws -> [String: JSONValue] {
        if let cached { return cached }
        let loaded = Dictionary(
            try await load().compactMap { item in item["id"]?.text.map { ($0, item) } },
            uniquingKeysWith: { first, _ in first }
        )
        cached = loaded
        return loaded
    }
}

extension JSONValue {
    subscript(key: String) -> JSONValue? {
        guard case let .object(fields) = self else { return nil }
        return fields[key]
    }

    var text: String? {
        guard case let .string(value) = self else { return nil }
        return value
    }

    var items: [JSONValue]? {
        guard case let .array(values) = self else { return nil }
        return values
    }
}
