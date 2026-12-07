import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract

/// Reads the Semantic Index's source records, and single items for live results, through one
/// `PermissionHostClient` under the caller's Scope Token. Text read here is embedded and dropped; it is
/// never written to the index.
struct SearchHostSources: Sendable {
    /// The most characters of one record that are embedded.
    static let maximumTextLength = 6_000
    private static let conversationPageSize = 100
    private static let conversationLimit = 5_000

    private let client = PermissionHostClient()
    private let scopeToken = ScopeToken.fromEnvironment()
    private let callerCwd = FileManager.default.currentDirectoryPath
    private let memoList = MemoListCache()

    private struct HostPage: Decodable {
        let results: [JSONValue]
        let nextCursor: String?
    }

    /// Every record of one domain the caller may read, as text ready to embed.
    func documents(in domain: SearchDomainKind, account: String?) async throws -> [SemanticSourceDocument] {
        switch domain {
        case .mail:
            let selection = account.map { ["--account", $0] } ?? ["--all-accounts"]
            return try await run(["mail", "search", "--all"] + selection + ["--", "-in:trash"])
                .results.compactMap(Self.emailDocument)
        case .messages:
            return try await conversationDocuments()
        case .memos:
            return try await memoDocuments()
        case .photos:
            return try await run(["photos", "query", "--all", "--view", "full"])
                .results.compactMap(Self.mediaAssetDocument)
        }
    }

    /// Reads one ranked candidate live, so a result never shows text the caller can no longer read.
    func hydrate(_ candidate: SemanticHydrationCandidate) async throws -> SemanticHydrationOutcome {
        let arguments: [String]
        let missingCode: String
        switch candidate.domain {
        case .mail:
            arguments = ["mail", "get", candidate.sourceID, "--view", "summary", "--account", candidate.accountScope]
            missingCode = "email_not_found"
        case .messages:
            arguments = ["messages", "thread", candidate.sourceID, "--view", "summary", "--lines", "5"]
            missingCode = "conversation_not_found"
        case .photos:
            arguments = ["photos", "get", candidate.sourceID, "--view", "summary"]
            missingCode = "not_found"
        case .memos:
            // Voice Memos has no single-recording read, so one listing serves every candidate of a search.
            do {
                let memos = try await memoList.items { try await run(["memos", "list", "--all"]).results }
                return memos[candidate.sourceID].map(SemanticHydrationOutcome.found) ?? .notFound
            } catch let error as SmithError where error.code == "scope_denied" {
                return .denied
            }
        }
        do {
            return try await run(arguments).results.first.map(SemanticHydrationOutcome.found) ?? .notFound
        } catch let error as SmithError where error.code == "scope_denied" {
            return .denied
        } catch let error as SmithError where error.code == missingCode {
            return .notFound
        }
    }

    private func run(_ arguments: [String]) async throws -> HostPage {
        let result = try await send(arguments)
        if let page = try? JSONDecoder().decode(HostPage.self, from: result.stdout) { return page }
        if let envelope = try? JSONDecoder().decode(SmithErrorEnvelope.self, from: result.stdout) {
            throw SmithError(
                exitCode: SmithExitCode(rawValue: result.exitCode) ?? .runtimeOrUncertainFailure,
                payload: envelope.error.withoutBuildInfo
            )
        }
        throw SmithError(
            code: "search_source_unreadable",
            message: "cobble \(arguments.prefix(2).joined(separator: " ")) returned no readable results.",
            exitCode: .runtimeOrUncertainFailure,
            retrySafe: true
        )
    }

    private func send(_ arguments: [String]) async throws -> PermissionHostOneShotResult {
        try await client.sendOneShot(PermissionHostWireRequest(
            kind: .oneShot, lane: .concurrent, buildCommit: SmithCore.buildCommit, callerCwd: callerCwd,
            callerInteractiveTTY: false, arguments: arguments, scopeToken: scopeToken
        ))
    }

    private func conversationDocuments() async throws -> [SemanticSourceDocument] {
        var documents: [SemanticSourceDocument] = []
        var cursor: String?
        repeat {
            let page = try await run(
                ["messages", "recent", "--limit", String(Self.conversationPageSize), "--context-since", "30d"]
                    + (cursor.map { ["--cursor", $0] } ?? [])
            )
            documents += page.results.compactMap(Self.conversationDocument)
            cursor = page.nextCursor
        } while cursor != nil && documents.count < Self.conversationLimit
        return documents
    }

    private func memoDocuments() async throws -> [SemanticSourceDocument] {
        var documents: [SemanticSourceDocument] = []
        for memo in try await run(["memos", "list", "--all"]).results {
            guard let id = memo["id"]?.text else { continue }
            var transcript = ""
            if memo["hasEmbeddedTranscript"] == .bool(true) {
                do {
                    let page = try await run(["memos", "transcript", id, "--view", "summary"])
                    transcript = page.results.first?["text"]?.text ?? ""
                } catch let error as SmithError where ["transcript_unavailable", "not_found"].contains(error.code) {
                    // A recording whose transcript cannot be read is still found by its title.
                }
            }
            documents.append(SemanticSourceDocument(
                domain: .memos, sourceID: id, updatedAt: Self.epochSeconds(memo["date"]?.text),
                title: memo["title"]?.text, text: Self.clipped(transcript)
            ))
        }
        return documents
    }

    private static func emailDocument(_ email: JSONValue) -> SemanticSourceDocument? {
        guard let id = email["emailId"]?.text, let account = email["account"]?.text else { return nil }
        let sender = email["sender"]?["name"]?.text ?? email["sender"]?["handle"]?.text
        let text = [sender.map { "from: \($0)" }, email["summary"]?.text].compactMap { $0 }
        return SemanticSourceDocument(
            domain: .mail, accountScope: account, sourceID: id,
            updatedAt: epochSeconds(email["dateReceived"]?.text),
            title: email["subject"]?.text, text: clipped(text.joined(separator: "\n"))
        )
    }

    private static func conversationDocument(_ conversation: JSONValue) -> SemanticSourceDocument? {
        guard let id = conversation["id"]?.text, conversation["error"] == nil else { return nil }
        var lines: [String] = []
        var newest: Int64 = 0
        for turn in conversation["turns"]?.items ?? [] {
            let speaker = turn["from"]?["name"]?.text ?? turn["from"]?["handle"]?.text ?? ""
            for message in turn["messages"]?.items ?? [] {
                newest = max(newest, epochSeconds(message["at"]?.text))
                if let text = message["text"]?.text, !text.isEmpty { lines.append("\(speaker): \(text)") }
            }
        }
        guard !lines.isEmpty else { return nil }
        return SemanticSourceDocument(
            domain: .messages, sourceID: id, updatedAt: newest,
            title: conversation["title"]?.text ?? conversation["label"]?.text,
            text: clipped(lines.joined(separator: "\n"))
        )
    }

    private static func mediaAssetDocument(_ asset: JSONValue) -> SemanticSourceDocument? {
        guard let id = asset["id"]?.text else { return nil }
        let keywords = (asset["keywords"]?.items ?? []).compactMap(\.text)
        let text = [asset["caption"]?.text, keywords.isEmpty ? nil : keywords.joined(separator: ", ")]
            .compactMap { $0 }.filter { !$0.isEmpty }
        // An asset with no words of its own has nothing a text model can match.
        guard !text.isEmpty || asset["title"]?.text?.isEmpty == false else { return nil }
        return SemanticSourceDocument(
            domain: .photos, sourceID: id, updatedAt: epochSeconds(asset["creationDate"]?.text),
            title: asset["title"]?.text, text: clipped(text.joined(separator: "\n"))
        )
    }

    private static func clipped(_ text: String) -> String {
        String(text.prefix(maximumTextLength))
    }

    private static func epochSeconds(_ timestamp: String?) -> Int64 {
        guard let timestamp else { return 0 }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: timestamp) { return Int64(date.timeIntervalSince1970) }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: timestamp).map { Int64($0.timeIntervalSince1970) } ?? 0
    }
}

// MARK: - Media for opt-in multimodal indexing

extension SearchHostSources {
    /// Domains whose media `--include-media` embeds: Voice Memos audio and Media Asset previews.
    static let mediaDomains: [SearchDomainKind] = [.memos, .photos]
    /// Longest edge of the photo previews the vision encoder reads; every budget resizes below it.
    static let previewMaxSize = 512
    /// Staging failures that leave one item for a later sync instead of failing the batch.
    private static let skippableStagingCodes: Set<String> = [
        "voice_memo_icloud_only", "voice_memo_stage_failed", "voice_memo_not_found", "not_found",
        "photo_export_failed", "asset_not_found"
    ]

    /// Every recording or image of `domain` the caller may read, with a fingerprint that changes when its media
    /// does. Recordings that live only in iCloud and deleted ones are left out.
    func mediaCandidates(in domain: SearchDomainKind) async throws -> [SemanticMediaCandidate] {
        switch domain {
        case .memos:
            return try await run(["memos", "list", "--all"]).results.compactMap { memo in
                guard let id = memo["id"]?.text, memo["local"] != .bool(false), memo["deleted"] != .bool(true) else {
                    return nil
                }
                let date = memo["date"]?.text ?? ""
                let duration: String
                switch memo["duration"] {
                case let .double(seconds)?: duration = String(seconds)
                case let .int(seconds)?: duration = String(seconds)
                default: duration = ""
                }
                return SemanticMediaCandidate(
                    domain: .memos, sourceID: id, updatedAt: Self.epochSeconds(date), modality: .audio,
                    fingerprint: "\(id):\(date):\(duration)"
                )
            }
        case .photos:
            return try await run(["photos", "query", "--all", "--media", "image"]).results.compactMap { asset in
                guard let id = asset["id"]?.text else { return nil }
                let created = asset["creationDate"]?.text ?? ""
                return SemanticMediaCandidate(
                    domain: .photos, sourceID: id, updatedAt: Self.epochSeconds(created), modality: .image,
                    fingerprint: "\(id):\(created):\(asset["isEdited"] == .bool(true) ? "edited" : "original")"
                )
            }
        case .mail, .messages:
            return []
        }
    }

    /// Copies one batch of media into `directory` through the Permission Host: Voice Memos via `memos stage`,
    /// Media Assets as `512 px` previews via `photos export`. An item that cannot be staged is skipped.
    func stageMedia(_ batch: [SemanticMediaCandidate], in directory: URL) async throws -> [StagedSemanticMedia] {
        var staged: [StagedSemanticMedia] = []
        for item in batch where item.domain == .memos {
            if let file = try await skippingUnstageable({ try await stageMemo(item.sourceID, in: directory) }) {
                staged.append(StagedSemanticMedia(candidate: item, stagedFileURL: file))
            }
        }
        let photos = batch.filter { $0.domain == .photos }
        guard !photos.isEmpty else { return staged }
        // One export for the batch; when it fails, each asset is tried alone so one bad asset is skipped.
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

    /// Stages one recording in the Permission Host, moves its audio into `directory`, and removes the host's own
    /// staging directory.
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

    /// Exports `ids` as previews into `directory`, keyed by Media Asset ID.
    private func exportPreviews(_ ids: [String], to directory: URL) async throws -> [String: URL] {
        let reply = try await send(
            ["photos", "export"] + ids
                + ["--out", directory.path, "--variant", "preview", "--max-size", String(Self.previewMaxSize)]
        )
        try Self.throwIfFailed(reply)
        let receipts = (try? JSONDecoder().decode(PhotoExportReply.self, from: reply.stdout).results) ?? []
        return receipts.reduce(into: [:]) { files, receipt in
            if let path = receipt.files.first?.path { files[receipt.id] = URL(fileURLWithPath: path) }
        }
    }

    private func skippingUnstageable<T>(_ body: () async throws -> T) async throws -> T? {
        do {
            return try await body()
        } catch let error as SmithError where Self.skippableStagingCodes.contains(error.code) {
            return nil
        }
    }

    private static func throwIfFailed(_ reply: PermissionHostOneShotResult) throws {
        guard reply.exitCode != 0 else { return }
        if let envelope = try? JSONDecoder().decode(SmithErrorEnvelope.self, from: reply.stdout) {
            throw SmithError(
                exitCode: SmithExitCode(rawValue: reply.exitCode) ?? .runtimeOrUncertainFailure,
                payload: envelope.error.withoutBuildInfo
            )
        }
        throw SmithError(
            code: "media_staging_failed",
            message: "The Permission Host could not stage media for the Semantic Index (exit \(reply.exitCode)).",
            exitCode: .runtimeOrUncertainFailure,
            retrySafe: true
        )
    }
}

/// The part of a `photos export` reply media staging reads: each Media Asset's exported files.
private struct PhotoExportReply: Decodable {
    struct Receipt: Decodable {
        let id: String
        let files: [ExportedFile]
    }

    struct ExportedFile: Decodable {
        let path: String
    }

    let results: [Receipt]
}

/// The Voice Memos listing of one search run, keyed by recording ID.
private actor MemoListCache {
    private var cached: [String: JSONValue]?

    func items(load: @Sendable () async throws -> [JSONValue]) async throws -> [String: JSONValue] {
        if let cached { return cached }
        var loaded: [String: JSONValue] = [:]
        for memo in try await load() {
            if let id = memo["id"]?.text { loaded[id] = memo }
        }
        cached = loaded
        return loaded
    }
}

private extension JSONValue {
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
