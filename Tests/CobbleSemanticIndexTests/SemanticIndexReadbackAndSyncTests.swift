// swiftlint:disable file_length
@testable import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite
import Testing
@testable import cobble

@Suite("Semantic Index readback and incremental sync regressions")
struct SemanticIndexReadbackAndSyncTests {
    private static let stamp: Int64 = 1_790_000_000

    @Test("A Conversation read error skips a hit without deleting its dated slice")
    func readErrorKeepsSlice() async throws {
        try await Self.withIndex { url in
            let documents = SemanticDocumentChunker.chunkConversation(sourceID: "chat-1", title: nil, messages: [
                Self.line("Pick up the parcel", at: Self.stamp)
            ])
            try await Self.seed(documents, domain: .messages, at: url)
            let source = SearchHostSources { _ in
                try Self.page([.object([
                    "id": .string("chat-1"), "turns": .array([]),
                    "error": .object(["code": .string("messages_load_failed"), "message": .string("Read interrupted")])
                ])])
            }
            let query = SemanticIndexQueryService(
                databaseURL: url, embedQuery: { try await Self.embed([$0]) }, hydrate: source.hydrate
            )
            let page = try await query.search(query: "parcel", requestedDomains: [.messages])
            #expect(page.results.isEmpty)
            #expect(try SemanticIndexDatabase.inspectStatus(at: url).totalVectors == 1)
        }
    }

    @Test("Incremental sync replaces a straddling slice and preserves earlier Messages in both Conversations")
    func incrementalScanPreservesStableSlices() async throws {
        try await Self.withIndex { url in
            let cutoff = Self.stamp
            let cursor = cutoff + SemanticDocumentChunker.defaultPauseSeconds
            let chats = [
                "chat-1": [cutoff - 20_000, cutoff - 120, cutoff + 120],
                "chat-2": [cutoff - 180, cutoff - 60]
            ]
            let seed = chats.flatMap { id, dates in
                SemanticDocumentChunker.chunkConversation(
                    sourceID: id, title: nil, messages: dates.map { Self.line("Activity \($0)", at: $0) }
                )
            }
            try await Self.seed(seed, domain: .messages, at: url)
            let database = try SmithSQLiteWritableDatabase(path: url.path)
            try database.run("INSERT INTO index_meta VALUES ('cursor:messages', ?)", [.text(Self.date(cursor))])
            let source = SearchHostSources { args in
                let flag = try #require(args.firstIndex(of: "--window-start"))
                let start = try #require(SearchHostSources.parseDate(args[flag + 1]))
                return try Self.page(chats.map { id, dates in
                    let visible = (dates + [cursor + 10]).filter { Double($0) >= start.timeIntervalSince1970 }
                    return .object(["id": .string(id), "lines": .array(visible.map {
                        .object(["timestamp": .int(Int($0)), "text": .string("Activity \($0)")])
                    })])
                })
            }
            try await Self.sync(source, domain: .messages, at: url, now: cursor + 60)
            let rows = try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
                try connection.query("SELECT span_start, span_end FROM index_items ORDER BY span_start") {
                    [$0.int64(at: 0), $0.int64(at: 1)]
                }
            }
            #expect(rows == [
                [cutoff - 20_000, cutoff - 20_000], [cutoff - 180, cutoff - 60],
                [cutoff - 120, cursor + 10], [cursor + 10, cursor + 10]
            ])
        }
    }

    @Test("Incomplete text remains searchable, retries at the same source date, and stops retrying on success",
          arguments: [SearchDomainKind.memos], [false, true])
    func incompleteTextIsRetried(domain: SearchDomainKind, sameText: Bool) async throws {
        try await Self.withIndex { url in
            let probe = TextSource(domain: domain, date: Self.date(Self.stamp), sameText: sameText)
            let source = SearchHostSources(send: probe.send)
            try await Self.sync(source, domain: domain, at: url)
            #expect(try SemanticIndexDatabase.inspectStatus(at: url).totalVectors == 1)
            let waiting = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: domain, at: url)
            #expect(waiting.isEmpty)

            await probe.makeTextAvailable()
            try await Self.sync(source, domain: domain, at: url)
            try await Self.sync(source, domain: domain, at: url)
            let complete = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: domain, at: url)
            #expect(complete.values.first == Self.stamp)
            #expect(await probe.fullTextReads == 1)
        }
    }

    @Test("A Schema v3 index is recreated as Schema v4 on the next sync and its records are read again")
    func v3IndexIsRecreatedAsV4() async throws {
        try await Self.withIndex { url in
            try SemanticIndexLexicalFTS5Tests.writeV3Index(at: url)
            #expect(try SemanticIndexDatabase.readIndexedTextTimestamps(domain: .calendar, at: url).isEmpty)

            let probe = TextSource(domain: .memos, date: Self.date(Self.stamp))
            await probe.makeTextAvailable()
            let scopedError = await #expect(throws: SmithError.self) {
                try await Self.sync(SearchHostSources(send: probe.send), domain: .memos, at: url)
            }
            #expect(scopedError?.code == "search_index_schema_mismatch")
            #expect(try SemanticIndexDatabase.readMetaValue("schema_version", at: url) == "3")

            let host = SearchHostSources(send: probe.send)
            _ = try await SemanticIndexSyncService(
                databaseURL: url,
                planSlice: { domain in
                    guard domain == .memos else { return SemanticSlicePlan(streamPages: { _ in }) }
                    return try await host.planSlice(in: domain, indexURL: url, rebuildFirst: false)
                },
                embedTexts: Self.embed
            ).sync(requestedDomains: nil, now: Date(timeIntervalSince1970: 1_780_000_000))
            #expect(try SemanticIndexDatabase.readMetaValue("schema_version", at: url) == "4")
            let status = try SemanticIndexDatabase.inspectStatus(at: url)
            #expect(status.totalVectors == 1)
            #expect(status.domainCounts == ["memos": 1])
            #expect(await probe.fullTextReads == 1)
        }
    }

    @Test("Automatic catch-up leaves an unchanged partial record for explicit sync and picks up a changed record",
          arguments: [SearchDomainKind.memos])
    func automaticCatchUpSkipsUnchangedPartialRecord(domain: SearchDomainKind) async throws {
        try await Self.withIndex { url in
            let original = TextSource(domain: domain, date: Self.date(Self.stamp))
            let source = SearchHostSources(send: original.send)
            try await Self.sync(source, domain: domain, at: url)
            await original.makeTextAvailable()

            try await Self.sync(source, domain: domain, at: url, repairIncomplete: false)
            #expect(await original.fullTextReads == 0)
            #expect(try SemanticIndexDatabase.inspectStatus(at: url).totalVectors == 1)

            let changed = TextSource(domain: domain, date: Self.date(Self.stamp + 60))
            await changed.makeTextAvailable()
            try await Self.sync(SearchHostSources(send: changed.send), domain: domain, at: url, repairIncomplete: false)
            #expect(await changed.fullTextReads == 1)
            let complete = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: domain, at: url)
            #expect(complete.values.first == Self.stamp + 60)
        }
    }

    @Test("A batch failure leaves a multi-slice record eligible for retry",
          arguments: [SearchDomainKind.memos], [false, true])
    func incompleteBatchDoesNotCompleteRecord(domain: SearchDomainKind, reusesFirstSlice: Bool) async throws {
        try await Self.withIndex { url in
            let batchLimit = 128
            let filler = (1...(reusesFirstSlice ? batchLimit : batchLimit - 1)).map { number in
                SemanticSourceDocument(
                    domain: domain, sourceID: "source-\(number)", updatedAt: Self.stamp, text: "Record \(number)"
                )
            }
            let first = SemanticSourceDocument(domain: domain, sourceID: "target", updatedAt: Self.stamp, text: "First")
            let last = SemanticSourceDocument(
                domain: domain, sourceID: "target", chunkID: "1", updatedAt: Self.stamp, text: "Second"
            )
            if reusesFirstSlice {
                let fallback = SemanticSourceDocument(
                    domain: domain, sourceID: first.sourceID, updatedAt: Self.stamp,
                    text: first.text, textComplete: false
                )
                try await Self.seed([fallback], domain: domain, at: url)
            }
            let failure = SecondEmbeddingBatchFails()
            let service = SemanticIndexSyncService(
                databaseURL: url, fetchDocuments: { _ in filler + [first, last] },
                embedTexts: { texts in
                    try await failure.check()
                    return try await Self.embed(texts)
                }
            )
            await #expect(throws: EmbeddingFailure.self) { _ = try await service.sync(requestedDomains: [domain]) }
            let waiting = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: domain, at: url)
            #expect(waiting["target"] == nil)
            #expect(try Self.targetSliceCount(at: url) == 1)

            let documents = filler + [first, last]
            let retry = SemanticIndexSyncService(
                databaseURL: url, planSlice: { _ in
                    let indexed = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: domain, at: url)
                    let pending = documents.filter { indexed[$0.sourceID] != $0.updatedAt }
                    return SemanticSlicePlan(
                        streamPages: { consume in try await consume(pending) },
                        activeSourceIDs: { Set(documents.map(\.sourceID)) }
                    )
                }, embedTexts: { texts in
                    #expect(texts.count == 1)
                    #expect(texts.first?.contains("Second") == true)
                    return try await Self.embed(texts)
                }
            )
            _ = try await retry.sync(requestedDomains: [domain])
            #expect(try Self.targetSliceCount(at: url) == 2)
            let complete = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: domain, at: url)
            #expect(complete["target"] == Self.stamp)
        }
    }

    private static func targetSliceCount(at url: URL) throws -> Int64? {
        try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
            try connection.query("SELECT COUNT(*) FROM index_items WHERE source_id = 'target'") {
                $0.int64(at: 0)
            }.first ?? nil
        }
    }

    private static func seed(_ docs: [SemanticSourceDocument], domain: SearchDomainKind, at url: URL) async throws {
        let service = SemanticIndexSyncService(databaseURL: url, fetchDocuments: { _ in docs }, embedTexts: embed)
        _ = try await service.sync(requestedDomains: [domain])
    }

    private static func sync(
        _ source: SearchHostSources, domain: SearchDomainKind, at url: URL,
        repairIncomplete: Bool = true, now: Int64 = stamp
    ) async throws {
        let date = Date(timeIntervalSince1970: Double(now))
        let service = SemanticIndexSyncService(
            databaseURL: url, planSlice: { domain in
                try await source.planSlice(
                    in: domain, indexURL: url, rebuildFirst: false,
                    repairIncomplete: repairIncomplete, now: date
                )
            }, embedTexts: embed
        )
        _ = try await service.sync(requestedDomains: [domain], now: date)
    }

    private static func withIndex(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder.appendingPathComponent("semantic-index.sqlite"))
    }

    private static func embed(_ texts: [String]) async throws -> EmbeddedTextBatch {
        let vector = [Float(1)] + Array(repeating: Float(0), count: SemanticVectorSpace.dimension - 1)
        return EmbeddedTextBatch(modelID: "model-v3", vectors: texts.map { _ in vector }, promptTokens: texts.count)
    }

    private static func date(_ timestamp: Int64) -> String {
        SearchHostSources.isoString(epochSeconds: timestamp)
    }

    private static func line(_ text: String, at timestamp: Int64) -> SemanticMessageLine {
        SemanticMessageLine(speaker: "Sam", text: text, timestamp: timestamp)
    }

    fileprivate static func page(_ items: [JSONValue]) throws -> PermissionHostOneShotResult {
        try PermissionHostOneShotResult(exitCode: 0, stdout: JSONEncoder().encode(["results": items]))
    }
}

extension SemanticIndexReadbackAndSyncTests {
    @Test("A Reminders read with warnings upserts what it returned and prunes nothing", arguments: [false, true])
    func partialRemindersReadNeverPrunes(partial: Bool) async throws {
        try await Self.withIndex { url in
            let seeded = ["rem-1", "rem-2"].map {
                SemanticSourceDocument(domain: .reminders, sourceID: $0, updatedAt: Self.stamp, text: "Task \($0)")
            }
            try await Self.seed(seeded, domain: .reminders, at: url)
            let source = SearchHostSources { _ in
                var page: [String: JSONValue] = ["results": .array([.object([
                    "id": .string("rem-1"), "title": .string("Renew passport"), "notes": .string("Bring photos")
                ])])]
                if partial { page["warnings"] = .array([.string("A Reminder List could not be read.")]) }
                return try PermissionHostOneShotResult(exitCode: 0, stdout: JSONEncoder().encode(page))
            }
            let plan = try await source.planSlice(in: .reminders, indexURL: url, rebuildFirst: false)
            #expect(plan.activeSourceIDs?() == (partial ? nil : ["rem-1"]))

            try await Self.sync(source, domain: .reminders, at: url)
            let indexed = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: .reminders, at: url)
            #expect(Set(indexed.keys) == (partial ? ["rem-1", "rem-2"] : ["rem-1"]))
            let rows = try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
                try connection.query("SELECT hex(content_hash) FROM index_items WHERE source_id = 'rem-1'") {
                    $0.string(at: 0)
                }
            }
            let reread = SearchHostSources.reminderDocuments(.object([
                "id": .string("rem-1"), "title": .string("Renew passport"), "notes": .string("Bring photos")
            ]))
            let expected = reread.map { SyncPage.contentHash($0).map { String(format: "%02X", $0) }.joined() }
            #expect(rows == expected)
        }
    }

    @Test("The vector space prefix hash derives from the live prompt formatters and matches its pinned digest")
    func prefixHashMatchesGoldenDigest() {
        let document = SemanticVectorSpace.formatDocument(title: "<title-or-none>", text: "")
        #expect(document == "title: <title-or-none> | text: ")
        #expect(SemanticVectorSpace.formatQuery("") == "task: search result | query: ")
        #expect(SemanticVectorSpace.prefixHash == "582d7d20474210fe")
        #expect(SemanticVectorSpace.id(modelRevision: "rev") == "rev:768:582d7d20474210fe")
    }

    @Test("Calendar sync reads two spans of at most four years, deduplicates, and keeps slices on a partial read",
          arguments: [nil, 0, 1] as [Int?])
    func calendarSyncSplitsIntoTwoReads(warningRead: Int?) async throws {
        try await Self.withIndex { url in
            let probe = CalendarSource(warningRead: warningRead)
            let now = Date(timeIntervalSince1970: Double(Self.stamp))
            let plan = try await SearchHostSources(send: probe.send).planSlice(
                in: .calendar, indexURL: url, rebuildFirst: false, now: now
            )
            let streamed = CalendarStreamedIDs()
            try await plan.streamPages { documents in await streamed.append(documents.map(\.sourceID)) }

            #expect(await streamed.ids == ["spanning", "event-1", "event-2"])
            #expect(plan.activeSourceIDs?() == (warningRead == nil ? ["spanning", "event-1", "event-2"] : nil))

            let calls = await probe.calls
            #expect(calls.count == 2)
            let bounds = try calls.map { args in
                try ["--from", "--to"].map { flag in
                    let index = try #require(args.firstIndex(of: flag))
                    return try #require(SearchHostSources.parseDate(args[index + 1]))
                }
            }
            let calendar = Calendar(identifier: .gregorian)
            for span in bounds {
                let limit = try #require(calendar.date(byAdding: .year, value: 4, to: span[0]))
                #expect(span[1] <= limit)
            }
            #expect(bounds.first?.last == bounds.last?.first)
            #expect(bounds.first?.first == now.addingTimeInterval(-5 * 365 * 86_400))
            #expect(bounds.last?.last == now.addingTimeInterval(2 * 365 * 86_400))
        }
    }

    @Test("A failed source read preserves indexed slices and a later successful retry replaces them",
          arguments: [SearchDomainKind.memos], [false, true])
    func failedRetryPreservesIndexedText(domain: SearchDomainKind, previouslyComplete: Bool) async throws {
        try await Self.withIndex { url in
            let sourceID = "memo-1"
            let sourceDate = Self.stamp + (previouslyComplete ? 60 : 0)
            let stored = ["Boarding pass", "Depart from gate twelve"].enumerated().map { index, text in
                SemanticSourceDocument(
                    domain: domain, sourceID: sourceID, chunkID: index == 0 ? "" : String(index),
                    updatedAt: Self.stamp, text: text, textComplete: previouslyComplete
                )
            }
            try await Self.seed(stored, domain: domain, at: url)
            let before = try Self.indexedTextRows(at: url)
            #expect(before.count == 2)

            let probe = TextSource(domain: domain, date: Self.date(sourceDate))
            await probe.interruptTextReads()
            let sources = SearchHostSources(send: probe.send)
            try await Self.sync(sources, domain: domain, at: url)
            #expect(await probe.fullTextReads == 1)
            #expect(try Self.indexedTextRows(at: url) == before)

            await probe.makeTextAvailable()
            try await Self.sync(sources, domain: domain, at: url)
            #expect(await probe.fullTextReads == 2)
            let updated = try Self.indexedTextRows(at: url)
            #expect(updated.count == 1)
            #expect(updated != before)
            let complete = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: domain, at: url)
            #expect(complete[sourceID] == sourceDate)
        }
    }

    @Test("A fallback cannot replace source text stored by another sync during embedding")
    func lateFallbackKeepsConcurrentSourceText() async throws {
        try await Self.withIndex { url in
            let fallback = SemanticSourceDocument(
                domain: .memos, sourceID: "memo-1", updatedAt: Self.stamp, text: "Memo title", textComplete: false
            )
            let transcript = SemanticSourceDocument(
                domain: .memos, sourceID: fallback.sourceID, updatedAt: Self.stamp, text: "Meet at the west entrance"
            )
            let service = SemanticIndexSyncService(
                databaseURL: url, fetchDocuments: { _ in [fallback] }, embedTexts: { texts in
                    // Write the complete transcript straight to SQLite (bypassing the sync lock) to verify
                    // SyncPage.store's DB-level defense against overwriting complete text with a stale fallback.
                    let database = try SemanticIndexDatabase(url: url)
                    let page = SyncPage(domain: .memos, account: nil, documents: [transcript])
                    _ = try page.beginWrite(in: database)
                    let embedded = try await Self.embed([transcript.canonicalPrefixedText])
                    try SyncPage.store([transcript], batch: embedded, in: database)
                    try page.finishWrite(in: database, replaceWindowStart: nil)
                    let batch = try await Self.embed(texts)
                    return EmbeddedTextBatch(modelID: "other-model", vectors: batch.vectors, promptTokens: texts.count)
                }
            )
            _ = try await service.sync(requestedDomains: [.memos])
            let indexed = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: .memos, at: url)
            #expect(indexed[transcript.sourceID] == Self.stamp)
            let status = try SemanticIndexDatabase.inspectStatus(at: url)
            #expect(status.totalVectors == 1)
            #expect(status.vectorSpaceId == SemanticVectorSpace.id(modelRevision: "model-v3"))
        }
    }

    private static func indexedTextRows(at url: URL) throws -> [[String?]] {
        try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
            try connection.query(
                "SELECT i.item_key, hex(i.content_hash), hex(v.vec_768), CAST(i.updated_at AS TEXT), "
                    + "CAST(i.text_complete AS TEXT) FROM index_items i "
                    + "JOIN index_vectors v ON v.item_key = i.item_key "
                    + "WHERE v.modality = 'text' ORDER BY i.item_key"
            ) { row in (0..<5).map { row.string(at: $0) } }
        }
    }
}

private enum EmbeddingFailure: Error { case interrupted }

extension SemanticIndexReadbackAndSyncTests {
    @Test("Memo sync requests hidden --segments and indexes timed spans beyond the 32k text cap")
    func memoSyncIndexesTimedSegmentsViaHiddenFlag() async throws {
        try await Self.withIndex { url in
            let chunkA = String(repeating: "alpha ", count: 4_000)
            let chunkB = String(repeating: "beta ", count: 4_000)
            let source = SearchHostSources { args in
                if args == ["memos", "get", "memo-timed", "--segments"] {
                    return try Self.page([.object([
                        "id": .string("memo-timed"),
                        "transcript": .string(chunkA + " " + chunkB),
                        "segments": .array([
                            .object(["start": .double(0), "end": .double(120), "text": .string(chunkA)]),
                            .object(["start": .double(125), "end": .double(240), "text": .string(chunkB)])
                        ])
                    ])])
                }
                return try Self.page([.object([
                    "id": .string("memo-timed"), "date": .string(Self.date(Self.stamp)),
                    "title": .string("Long Talk"), "local": .bool(true), "hasTranscript": .bool(true)
                ])])
            }
            try await Self.sync(source, domain: .memos, at: url)
            let spans = try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
                try connection.query("SELECT span_start, span_end FROM index_items ORDER BY span_start") {
                    [$0.int64(at: 0), $0.int64(at: 1)]
                }
            }
            #expect(spans.count >= 2)
            #expect(spans.first?.first == Self.stamp)
            #expect(spans.last?.last == Self.stamp + 240)
        }
    }
}
private enum TextReadFailure: Error { case interrupted }

private actor SecondEmbeddingBatchFails {
    private var calls = 0

    func check() throws {
        calls += 1
        if calls == 2 { throw EmbeddingFailure.interrupted }
    }
}

private actor TextSource {
    let domain: SearchDomainKind
    let date: String
    let sameText: Bool
    private var textAvailable = false
    private var readInterrupted = false
    private(set) var fullTextReads = 0

    init(domain: SearchDomainKind, date: String, sameText: Bool = false) {
        self.domain = domain
        self.date = date
        self.sameText = sameText
    }

    func makeTextAvailable() {
        textAvailable = true
        readInterrupted = false
    }

    func interruptTextReads() {
        textAvailable = true
        readInterrupted = true
    }

    func send(_ args: [String]) async throws -> PermissionHostOneShotResult {
        let reply = SemanticIndexReadbackAndSyncTests.page
        let title = "Untitled Recording"
        if args.prefix(2).elementsEqual(["memos", "get"]), args.contains("--segments"), textAvailable {
            fullTextReads += 1
            if readInterrupted { throw TextReadFailure.interrupted }
            return try reply([.object(["transcript": .string(sameText ? title : "The key is at reception")])])
        }
        return try reply([.object([
            "id": .string("memo-1"), "date": .string(date), "title": .string(title),
            "local": .bool(false), "hasTranscript": .bool(textAvailable)
        ])])
    }
}

private actor CalendarSource {
    private let warningRead: Int?
    private(set) var calls: [[String]] = []

    init(warningRead: Int?) { self.warningRead = warningRead }

    func send(_ args: [String]) async throws -> PermissionHostOneShotResult {
        let read = calls.count
        calls.append(args)
        let results = ["spanning", "event-\(read + 1)"].map { id in
            JSONValue.object(["id": .string(id), "title": .string("Planning \(id)")])
        }
        var page: [String: JSONValue] = ["results": .array(results)]
        if read == warningRead { page["warnings"] = .array([.string("A Calendar could not be read.")]) }
        return try PermissionHostOneShotResult(exitCode: 0, stdout: JSONEncoder().encode(page))
    }
}

private actor CalendarStreamedIDs {
    private(set) var ids: [String] = []

    func append(_ more: [String]) { ids += more }
}
