@testable import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite
import Testing
@testable import cobble

@Suite("End-of-Charter Semantic Index paging, freshness, and Rule 7 guards")
struct EndOfCharterSyncTests {
    private static let stamp: Int64 = 1_790_000_000

    @Test("Messages full scan reassembles partial Conversations and prunes emptied chats")
    func messagesPartialReassemblyAndEmptiedPruning() async throws {
        try await Self.withTempDir { dir in
            let url = dir.appendingPathComponent("semantic-index.sqlite")
            let seedDocs = [
                SemanticSourceDocument(domain: .messages, sourceID: "chat-active", updatedAt: Self.stamp, text: "Old"),
                SemanticSourceDocument(domain: .messages, sourceID: "chat-emptied", updatedAt: Self.stamp, text: "Gone")
            ]
            _ = try await SemanticIndexSyncService(
                databaseURL: url, fetchDocuments: { _ in seedDocs }, embedTexts: Self.embed
            ).sync(requestedDomains: [.messages])

            let source = SearchHostSources { args in
                if args.contains("--after") {
                    return try Self.encodePage([
                        Self.chatJSON(id: "chat-active", title: "Alex", speaker: "Me",
                                      text: "Second half", stamp: Self.stamp + 30),
                        .object(["id": .string("chat-emptied"), "title": .string("Deleted"), "lines": .array([])])
                    ])
                }
                return try Self.encodePage([
                    Self.chatJSON(id: "chat-active", title: "Alex", speaker: "Alex",
                                  text: "First half", stamp: Self.stamp, partial: true)
                ], nextCursor: "1:100:1")
            }
            _ = try await SemanticIndexSyncService(
                databaseURL: url,
                planSlice: { try await source.planSlice(in: $0, indexURL: url, rebuildFirst: false) },
                embedTexts: Self.embed
            ).sync(requestedDomains: [.messages])
            let indexed = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: .messages, at: url)
            #expect(Set(indexed.keys) == ["chat-active"])
        }
    }

    @Test("Messages scan withholds activeSourceIDs when any page reports warnings (Rule 7)")
    func messagesWarningOnLaterPageGuardsPruning() async throws {
        try await Self.withTempDir { dir in
            let url = dir.appendingPathComponent("semantic-index.sqlite")
            let warned = SearchHostSources { args in
                if args.contains("--after") {
                    return try Self.encodePage([], warnings: ["Could not decode attributedBody for 1 Messages."])
                }
                return try Self.encodePage([
                    Self.chatJSON(id: "chat-new", title: "Sam", speaker: "Sam", text: "Hello", stamp: Self.stamp)
                ], nextCursor: "2")
            }
            let plan = try await warned.planSlice(in: .messages, indexURL: url, rebuildFirst: true)
            try await plan.streamPages { _ in }
            #expect(plan.activeSourceIDs?() == nil)
        }
    }

    @Test("Incremental Messages sync withholds emptiedSourceIDs when a page reports warnings (Rule 7)")
    func incrementalMessagesWarningBlocksEmptiedPruning() async throws {
        try await Self.withTempDir { dir in
            let url = dir.appendingPathComponent("semantic-index.sqlite")
            let seed = [
                SemanticSourceDocument(domain: .messages, sourceID: "chat-warn", updatedAt: Self.stamp, text: "Kept")
            ]
            _ = try await SemanticIndexSyncService(
                databaseURL: url, fetchDocuments: { _ in seed }, embedTexts: Self.embed
            ).sync(requestedDomains: [.messages])

            let warnedIncremental = SearchHostSources { _ in
                try Self.encodePage(
                    [.object(["id": .string("chat-warn"), "title": .string("Alex"), "lines": .array([])])],
                    warnings: ["Could not decode attributedBody for 1 Messages during scan."]
                )
            }
            _ = try await SemanticIndexSyncService(
                databaseURL: url,
                planSlice: { try await warnedIncremental.planSlice(in: $0, indexURL: url, rebuildFirst: false) },
                embedTexts: Self.embed
            ).sync(requestedDomains: [.messages])

            let indexed = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: .messages, at: url)
            #expect(Set(indexed.keys) == ["chat-warn"])
        }
    }

    @Test("Photos sync prunes cleared text entries when metadata becomes empty")
    func photosClearedMetadataPrunesStaleTextEntry() async throws {
        try await Self.withTempDir { dir in
            let url = dir.appendingPathComponent("semantic-index.sqlite")
            let seed = [
                SemanticSourceDocument(domain: .photos, sourceID: "asset-kept", updatedAt: Self.stamp, text: "Keep"),
                SemanticSourceDocument(domain: .photos, sourceID: "asset-cleared", updatedAt: Self.stamp, text: "Gone")
            ]
            _ = try await SemanticIndexSyncService(
                databaseURL: url, fetchDocuments: { _ in seed }, embedTexts: Self.embed
            ).sync(requestedDomains: [.photos])

            let clearedSource = SearchHostSources { _ in
                try Self.encodePage([
                    Self.photoJSON(
                        id: "asset-kept", caption: "Still captioned",
                        stamp: Self.stamp, adjusted: "2026-12-10T10:00:00Z"
                    ),
                    .object([
                        "id": .string("asset-cleared"),
                        "creationDate": .string(SearchHostSources.isoString(epochSeconds: Self.stamp))
                    ])
                ])
            }
            _ = try await SemanticIndexSyncService(
                databaseURL: url,
                planSlice: { try await clearedSource.planSlice(in: $0, indexURL: url, rebuildFirst: false) },
                embedTexts: Self.embed
            ).sync(requestedDomains: [.photos])

            let indexed = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: .photos, at: url)
            #expect(Set(indexed.keys) == ["asset-kept"])
        }
    }

    @Test("Photos sync paginates across cursors and tracks adjustmentTimestamp in media fingerprints")
    func photosPagedSyncAndAdjustmentFingerprint() async throws {
        try await Self.withTempDir { dir in
            let url = dir.appendingPathComponent("semantic-index.sqlite")
            let pagedSource = SearchHostSources { args in
                if args.contains("--cursor") {
                    return try Self.encodePage([Self.photoJSON(
                        id: "asset-2", caption: "Mountain trail", stamp: Self.stamp + 60,
                        adjusted: "2026-12-10T15:00:00Z"
                    )])
                }
                return try Self.encodePage([Self.photoJSON(
                    id: "asset-1", caption: "Harbor sunset", stamp: Self.stamp,
                    adjusted: "2026-12-09T12:00:00Z"
                )], nextCursor: "page-2")
            }

            let plan = try await pagedSource.planSlice(in: .photos, indexURL: url, rebuildFirst: false)
            let docs = DocCollector()
            try await plan.streamPages { await docs.append($0) }
            #expect(Set(await docs.sourceIDs) == ["asset-1", "asset-2"])
            #expect(plan.activeSourceIDs?() == ["asset-1", "asset-2"])

            let media = try await pagedSource.mediaCandidates(in: .photos)
            #expect(media.map(\.sourceID) == ["asset-1", "asset-2"])
            #expect(media[0].fingerprint.contains("2026-12-09T12:00:00Z"))
            #expect(media[1].fingerprint.contains("2026-12-10T15:00:00Z"))

            let hydratedArgs = ArgCollector()
            let hydrator = SearchHostSources { args in
                await hydratedArgs.append(args)
                return try Self.encodePage([.object([
                    "id": .string("asset-1"),
                    "originalFilename": .string("IMG_0001.HEIC"),
                    "mediaKind": .string("image")
                ])])
            }
            let outcome = try await hydrator.hydrate(SemanticHydrationCandidate(
                itemKey: "photos::asset-1", domain: .photos, accountScope: "",
                sourceID: "asset-1", score: 0.9
            ))
            #expect(await hydratedArgs.calls == [["photos", "get", "asset-1", "--compact"]])
            guard case let .found(item) = outcome else {
                Issue.record("Expected compact hydrated photo item")
                return
            }
            #expect(item["id"]?.text == "asset-1" && item["persons"] == nil && item["exif"] == nil)
        }
    }

    @Test("Photos media staging skips degraded previews and real PhotoKit export error codes")
    func photosMediaStagingSkipsDegradedAndRealErrors() async throws {
        try await Self.withTempDir { dir in
            let batchDir = dir.appendingPathComponent("stage", isDirectory: true)
            try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)
            let degradedFile = batchDir.appendingPathComponent("degraded.jpg")
            let crispFile = batchDir.appendingPathComponent("crisp.jpg")
            try Data("low-res".utf8).write(to: degradedFile)
            try Data("full-res".utf8).write(to: crispFile)

            let stager = SearchHostSources { args in
                if args.contains("asset-cloud") {
                    return SmithRenderer.renderError(SmithError(
                        code: "icloud_download_required",
                        message: "Requires iCloud network access.",
                        exitCode: .permissionOrGuardBlocked
                    ))
                }
                return try Self.encodePage([
                    .object([
                        "id": .string("asset-1"), "variant": .string("preview"), "degraded": .bool(true),
                        "files": .array([.object(["path": .string(degradedFile.path)])])
                    ]),
                    .object([
                        "id": .string("asset-2"), "variant": .string("preview"), "degraded": .bool(false),
                        "files": .array([.object(["path": .string(crispFile.path)])])
                    ])
                ])
            }
            let candidates = ["asset-1", "asset-2", "asset-cloud"].map { id in
                SemanticMediaCandidate(
                    domain: .photos, sourceID: id, updatedAt: Self.stamp, modality: .image, fingerprint: id
                )
            }
            let staged = try await stager.stageMedia(candidates, in: batchDir)
            #expect(staged.map(\.candidate.sourceID) == ["asset-2"])
            #expect(!FileManager.default.fileExists(atPath: degradedFile.path))
            #expect(FileManager.default.fileExists(atPath: crispFile.path))

            let fatalExportStager = SearchHostSources { _ in
                SmithRenderer.renderError(SmithError(
                    code: "export_failed",
                    message: "Systemic PhotoKit export failure."
                ))
            }
            await #expect(throws: SmithError.self) {
                _ = try await fatalExportStager.stageMedia([candidates[0]], in: batchDir)
            }
        }
    }

    private static func chatJSON(
        id: String, title: String, speaker: String, text: String, stamp: Int64, partial: Bool = false
    ) -> JSONValue {
        var obj: [String: JSONValue] = [
            "id": .string(id), "title": .string(title),
            "lines": .array([.object([
                "speaker": .string(speaker), "text": .string(text), "timestamp": .int(Int(stamp))
            ])])
        ]
        if partial { obj["isPartial"] = .bool(true) }
        return .object(obj)
    }

    private static func photoJSON(id: String, caption: String, stamp: Int64, adjusted: String) -> JSONValue {
        .object([
            "id": .string(id), "caption": .string(caption),
            "creationDate": .string(SearchHostSources.isoString(epochSeconds: stamp)),
            "isEdited": .bool(true), "adjustmentTimestamp": .string(adjusted)
        ])
    }

    private static func withTempDir(_ body: (URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-eoc-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await body(dir)
    }

    private static func encodePage(
        _ results: [JSONValue], nextCursor: String? = nil, warnings: [String]? = nil
    ) throws -> PermissionHostOneShotResult {
        var obj: [String: JSONValue] = ["results": .array(results)]
        if let nextCursor { obj["nextCursor"] = .string(nextCursor) }
        if let warnings { obj["warnings"] = .array(warnings.map(JSONValue.string)) }
        return PermissionHostOneShotResult(exitCode: 0, stdout: try JSONEncoder().encode(JSONValue.object(obj)))
    }

    private static func embed(_ texts: [String]) async throws -> EmbeddedTextBatch {
        let vector = [Float(1)] + Array(repeating: Float(0), count: SemanticVectorSpace.dimension - 1)
        return EmbeddedTextBatch(modelID: "model-v3", vectors: texts.map { _ in vector }, promptTokens: texts.count)
    }
}

private actor DocCollector {
    private(set) var sourceIDs: [String] = []
    func append(_ docs: [SemanticSourceDocument]) { sourceIDs += docs.map(\.sourceID) }
}

private actor ArgCollector {
    private(set) var calls: [[String]] = []
    func append(_ args: [String]) { calls.append(args) }
}
