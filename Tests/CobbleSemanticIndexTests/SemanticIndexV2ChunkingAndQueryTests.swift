// swiftlint:disable file_length
import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite
import Testing

@Suite("Semantic Index v2 Multi-Slice Chunking, Date Bounds, Auto-Sync, and Shipped Skill")
struct SemanticIndexV2ChunkingAndQueryTests {
    @Test("Conversation session chunking splits on 3h pauses and filters slice timestamps in SQLite")
    func conversationSessionSlicingAndDateFiltering() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("semantic-index.sqlite")
        let chunks = Self.sampleConversationChunks()
        #expect(chunks.count == 2)
        #expect(chunks[0].spanStart == 1_710_000_000)
        #expect(chunks[0].spanEnd == 1_710_000_180)
        #expect(chunks[1].spanStart == 1_720_000_000)
        #expect(chunks[1].spanEnd == 1_720_000_300)

        let status = try await Self.syncConversation(chunks, to: indexURL)
        #expect(status.domainCounts == ["messages": 1])
        #expect(status.totalVectors == 2)
        let rawBytes = try Data(contentsOf: indexURL)
        #expect(rawBytes.range(of: Data("dentist receipt".utf8)) == nil)
        #expect(rawBytes.range(of: Data("Lisbon".utf8)) == nil)

        let queryService = Self.makeConversationQuery(indexURL: indexURL)
        let both = try await queryService.search(query: "dentist", requestedDomains: [.messages])
        #expect(both.results.count == 2)
        #expect(both.results.first?.spanStart != nil)
        #expect(both.results.first?.spanEnd != nil)

        let earlyOnly = try await queryService.search(
            query: "dentist", requestedDomains: [.messages], before: 1_715_000_000
        )
        #expect(earlyOnly.results.count == 1)
        #expect(earlyOnly.results.first?.item == .object(["id": .string("chat-42"), "spanStart": .int(1_710_000_000)]))

        await #expect(throws: SmithError.self) {
            _ = try await queryService.search(
                query: "dentist", requestedDomains: [.messages], since: 1_720_000_000, before: 1_710_000_000
            )
        }
    }

    @Test("A plan's removeSourceIDs deletes every slice of an excluded Conversation and keeps the rest")
    func removeSourceIDsDeletesExcludedConversation() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("semantic-index.sqlite")
        let kept = SemanticDocumentChunker.chunkConversation(sourceID: "chat-7", title: "Sam", messages: [
            SemanticMessageLine(speaker: "Sam", text: "Dinner Friday?", timestamp: 1_730_000_000)
        ])
        _ = try await Self.syncConversation(Self.sampleConversationChunks() + kept, to: indexURL)
        #expect(try SemanticIndexDatabase.inspectStatus(at: indexURL).totalVectors == 3)

        let pruning = SemanticIndexSyncService(
            databaseURL: indexURL,
            planSlice: { _ in
                SemanticSlicePlan(
                    streamPages: { _ in }, replaceWindowStart: { _ in Int64.min }, removeSourceIDs: { ["chat-42"] }
                )
            },
            embedTexts: { _ in EmbeddedTextBatch(modelID: "model-v3", vectors: [], promptTokens: 0) }
        )
        let status = try await pruning.sync(requestedDomains: [.messages])
        #expect(status.domainCounts == ["messages": 1])
        #expect(status.totalVectors == 1)
    }

    @Test("An empty hydrated Conversation slice tombstones only that slice and keeps remaining slices")
    func emptyConversationSliceTombstonesSingleSlice() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("semantic-index.sqlite")
        _ = try await Self.syncConversation(Self.sampleConversationChunks(), to: indexURL)

        let sliceDeleting = SemanticIndexQueryService(
            databaseURL: indexURL,
            embedQuery: { _ in
                EmbeddedTextBatch(modelID: "model-v3", vectors: [Self.combo(0.8, 0.6)], promptTokens: 4)
            },
            hydrate: { candidate in
                if candidate.spanStart == 1_710_000_000 { return .emptySlice }
                return .found(.object(["id": .string(candidate.sourceID)]))
            }
        )
        let remaining = try await sliceDeleting.search(query: "dentist", requestedDomains: [.messages])
        #expect(remaining.results.count == 1)
        let afterStatus = try SemanticIndexDatabase.inspectStatus(at: indexURL)
        #expect(afterStatus.domainCounts == ["messages": 1])
        #expect(afterStatus.totalVectors == 1)
    }

    @Test("Multi-slice Voice Memo deduplicates to its strongest slice score and notFound tombstones every slice")
    func multiSliceMemoDeduplicatesAndTombstonesCleanly() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("semantic-index.sqlite")

        let longBody = String(repeating: "intro paragraph words ", count: 90)
            + "\nCRITICAL ROOF INSPECTION ESTIMATE $1,450\n"
            + String(repeating: "closing legal footer text ", count: 90)
        let slices = SemanticDocumentChunker.chunkTextRecord(
            domain: .memos, sourceID: "memo-900",
            updatedAt: 1_790_000_000, title: "Building Maintenance",
            headerPrefix: "speaker: Facilities", body: longBody, maxChunkChars: 900
        )
        #expect(slices.count >= 3)
        #expect(slices[0].chunkID.isEmpty)
        #expect(slices[1].chunkID == "1")

        let sync = SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { domain in domain == .memos ? slices : [] },
            embedTexts: { texts in
                let vectors = texts.map { $0.contains("ROOF INSPECTION") ? Self.axis(0) : Self.axis(2) }
                return EmbeddedTextBatch(modelID: "model-v3", vectors: vectors, promptTokens: texts.count * 10)
            }
        )
        let status = try await sync.sync(requestedDomains: [.memos])
        #expect(status.domainCounts == ["memos": 1])
        #expect(status.totalVectors == slices.count)
        let indexed = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: .memos, at: indexURL)
        #expect(indexed["memo-900"] == 1_790_000_000)

        let query = SemanticIndexQueryService(
            databaseURL: indexURL,
            embedQuery: { _ in EmbeddedTextBatch(modelID: "model-v3", vectors: [Self.axis(0)], promptTokens: 4) },
            hydrate: { .found(.object(["id": .string($0.sourceID)])) }
        )
        let hits = try await query.search(query: "roof estimate", requestedDomains: [.memos])
        #expect(hits.results.count == 1)
        #expect(abs((hits.results.first?.score ?? 0) - 1.0) < 1e-5)

        let tombstoning = SemanticIndexQueryService(
            databaseURL: indexURL,
            embedQuery: { _ in EmbeddedTextBatch(modelID: "model-v3", vectors: [Self.axis(0)], promptTokens: 4) },
            hydrate: { _ in .notFound }
        )
        let gone = try await tombstoning.search(query: "roof estimate", requestedDomains: [.memos])
        #expect(gone.results.isEmpty)
        #expect(try SemanticIndexDatabase.inspectStatus(at: indexURL).totalVectors == 0)
    }

    @Test("needsAutoSync skips uninitialized index, fires past 15m, and default sync soft-skips blocked domains")
    func autoSyncGateAndSoftSkipOnDefaultSync() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("semantic-index.sqlite")
        let baseNow = Date(timeIntervalSince1970: 1_796_650_000)

        #expect(try !SemanticIndexDatabase.needsAutoSync(domains: [.memos], at: indexURL, now: baseNow))
        #expect(try SemanticIndexDatabase.syncedDomains(at: indexURL).isEmpty)

        let sync = SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { domain in
                if domain == .calendar {
                    throw SmithError(
                        code: "calendar_permission_required",
                        message: "Calendar access is not determined.",
                        exitCode: .permissionOrGuardBlocked
                    )
                }
                return [SemanticSourceDocument(
                    domain: domain, sourceID: "\(domain.rawValue)-1", updatedAt: 100, title: "Item", text: "Body"
                )]
            },
            embedTexts: { texts in
                EmbeddedTextBatch(
                    modelID: "model-v3", vectors: texts.map { _ in Self.axis(0) }, promptTokens: texts.count
                )
            }
        )

        let status = try await sync.sync(now: baseNow)
        #expect(status.domainCounts.count == 4)
        #expect(status.domainCounts["calendar"] == nil)
        #expect(status.warning?.contains("Skipped calendar") == true)
        #expect(try !SemanticIndexDatabase.syncedDomains(at: indexURL).contains(.calendar))
        #expect(try SemanticIndexDatabase.syncedDomains(at: indexURL).count == 4)

        await #expect(throws: SmithError.self) {
            _ = try await sync.sync(requestedDomains: [.calendar], now: baseNow)
        }

        #expect(try !SemanticIndexDatabase.needsAutoSync(
            domains: [.memos, .messages], at: indexURL, now: baseNow.addingTimeInterval(10 * 60)
        ))
        #expect(try SemanticIndexDatabase.needsAutoSync(
            domains: [.memos, .messages], at: indexURL, now: baseNow.addingTimeInterval(16 * 60)
        ))
    }
}

extension SemanticIndexV2ChunkingAndQueryTests {
    @Test("Querying a mismatched schema version refuses without erasing the index")
    func mismatchedSchemaPreservesIndex() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let legacyURL = dir.appendingPathComponent("legacy-v2.sqlite")
        let legacyDB = try SmithSQLiteWritableDatabase(path: legacyURL.path)
        try legacyDB.execute("CREATE TABLE index_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);")
        try legacyDB.run("INSERT INTO index_meta (key, value) VALUES ('schema_version', '2'), ('sentinel', 'keep')")

        let queryLegacy = SemanticIndexQueryService(
            databaseURL: legacyURL,
            embedQuery: { _ in EmbeddedTextBatch(modelID: "model-v3", vectors: [Self.axis(0)], promptTokens: 2) },
            hydrate: { _ in .notFound }
        )
        let mismatch = await #expect(throws: SmithError.self) {
            _ = try await queryLegacy.search(query: "dentist", requestedDomains: [.calendar])
        }
        #expect(mismatch?.code == "search_index_schema_mismatch")
        #expect(try SemanticIndexDatabase.readMetaValue("sentinel", at: legacyURL) == "keep")
    }

    @Test("Rescheduling a hash-identical Event refreshes updated_at without re-embedding")
    func hashIdenticalEventRefreshesDateWithoutReembedding() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("semantic-index.sqlite")
        let tuesday: Int64 = 1_710_000_000
        let friday: Int64 = 1_710_259_200
        let dateBox = LockedValue<Int64>(tuesday)
        let embedCount = LockedValue<Int>(0)
        let sync = SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { domain in
                guard domain == .calendar else { return [] }
                return [SemanticSourceDocument(
                    domain: .calendar, sourceID: "evt-1", updatedAt: dateBox.get(),
                    title: "Dentist", text: "Downtown clinic"
                )]
            },
            embedTexts: { texts in
                embedCount.update { $0 += texts.count }
                return EmbeddedTextBatch(
                    modelID: "model-v3", vectors: texts.map { _ in Self.axis(0) }, promptTokens: texts.count
                )
            }
        )
        _ = try await sync.sync(requestedDomains: [.calendar])
        dateBox.set(friday)
        _ = try await sync.sync(requestedDomains: [.calendar])
        #expect(embedCount.get() == 1)

        let query = SemanticIndexQueryService(
            databaseURL: indexURL,
            embedQuery: { _ in EmbeddedTextBatch(modelID: "model-v3", vectors: [Self.axis(0)], promptTokens: 2) },
            hydrate: { .found(.object(["id": .string($0.sourceID)])) }
        )
        let hits = try await query.search(query: "dentist", requestedDomains: [.calendar], since: friday - 60)
        #expect(hits.results.map(\.id) == ["evt-1"])
    }

    @Test("Prefetch streaming delivers every burst page without dropping a final buffered page")
    func prefetchStreamingDeliversEveryBurstPage() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("burst-index.sqlite")
        let pageCount = 24
        let sync = SemanticIndexSyncService(
            databaseURL: indexURL,
            planSlice: { _ in
                SemanticSlicePlan(streamPages: { consume in
                    for idx in 0..<pageCount {
                        try await consume([SemanticSourceDocument(
                            domain: .reminders, sourceID: "rem-\(idx)", updatedAt: Int64(idx),
                            title: "Task \(idx)", text: "Body \(idx)"
                        )])
                    }
                })
            },
            embedTexts: { texts in
                try await Task.sleep(for: .milliseconds(2))
                return EmbeddedTextBatch(
                    modelID: "model-v3", vectors: texts.map { _ in Self.axis(0) }, promptTokens: texts.count
                )
            }
        )
        let status = try await sync.sync(requestedDomains: [.reminders])
        #expect(status.domainCounts == ["reminders": pageCount])
        #expect(status.totalVectors == pageCount)
    }

    @Test("Public-safe search Shipped Skill lives in skills/search/ and is cross-linked across domain skills")
    func searchShippedSkillPackaging() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let skillURL = repoRoot.appendingPathComponent("skills/search/SKILL.md")
        #expect(FileManager.default.fileExists(atPath: skillURL.path))
        #expect(!FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent(".agents/skills/search").path))
        #expect(!FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent(".claude/skills/search").path))

        let skillText = try String(contentsOf: skillURL, encoding: .utf8)
        for required in ["name: search", "cobble search", "cobble classify", "Semantic Index"] {
            #expect(skillText.contains(required), "Missing \(required) in skills/search/SKILL.md")
        }
        #expect(!skillText.contains("Scope Token"))
        let agentsText = try String(contentsOf: repoRoot.appendingPathComponent("AGENTS.md"), encoding: .utf8)
        #expect(agentsText.contains("skills/search/"))
        for domainSkill in ["messages", "calendar", "reminders", "contacts", "photos", "transcribe"] {
            let text = try String(
                contentsOf: repoRoot.appendingPathComponent("skills/\(domainSkill)/SKILL.md"), encoding: .utf8
            )
            #expect(text.contains("the search skill"), "Missing search skill pointer in skills/\(domainSkill)/SKILL.md")
            #expect(!text.contains("Emails"), "Retired Mail search claim in skills/\(domainSkill)/SKILL.md")
        }
        let contactsText = try String(
            contentsOf: repoRoot.appendingPathComponent("skills/contacts/SKILL.md"), encoding: .utf8
        )
        #expect(contactsText.contains("Contact Card lookups stay in `cobble contacts`"))
        #expect(!contactsText.contains("meaning search across Contact Cards"))
    }
}

extension SemanticIndexV2ChunkingAndQueryTests {
    fileprivate static func sampleConversationChunks() -> [SemanticSourceDocument] {
        let messages = [
            SemanticMessageLine(speaker: "Alex", text: "How much was the dentist receipt?", timestamp: 1_710_000_000),
            SemanticMessageLine(speaker: "Sam", text: "It was $140 total.", timestamp: 1_710_000_180),
            SemanticMessageLine(speaker: "Alex", text: "Booked flights to Lisbon.", timestamp: 1_720_000_000),
            SemanticMessageLine(speaker: "Sam", text: "Terminal 4 at 8am.", timestamp: 1_720_000_300)
        ]
        return SemanticDocumentChunker.chunkConversation(sourceID: "chat-42", title: "Alex", messages: messages)
    }

    fileprivate static func syncConversation(
        _ chunks: [SemanticSourceDocument], to indexURL: URL
    ) async throws -> SearchIndexStatus {
        let sync = SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { domain in domain == .messages ? chunks : [] },
            embedTexts: { texts in
                let vectors = texts.map { $0.contains("dentist") ? Self.axis(0) : Self.axis(1) }
                return EmbeddedTextBatch(modelID: "model-v3", vectors: vectors, promptTokens: texts.count * 8)
            }
        )
        return try await sync.sync(requestedDomains: [.messages])
    }

    fileprivate static func makeConversationQuery(indexURL: URL) -> SemanticIndexQueryService {
        SemanticIndexQueryService(
            databaseURL: indexURL,
            embedQuery: { _ in
                EmbeddedTextBatch(modelID: "model-v3", vectors: [Self.combo(0.8, 0.6)], promptTokens: 4)
            },
            hydrate: { candidate in
                .found(.object([
                    "id": .string(candidate.sourceID),
                    "spanStart": .int(Int(candidate.spanStart ?? 0))
                ]))
            }
        )
    }

    fileprivate static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-v2-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    fileprivate static func axis(_ index: Int) -> [Float] {
        var vec = [Float](repeating: 0, count: 768)
        vec[index] = 1
        return vec
    }

    fileprivate static func combo(_ first: Float, _ second: Float) -> [Float] {
        var vec = [Float](repeating: 0, count: 768)
        vec[0] = first
        vec[1] = second
        return vec
    }
}

private final class LockedValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) { self.value = value }
    func get() -> T { lock.withLock { value } }
    func set(_ next: T) { lock.withLock { value = next } }
    func update(_ body: (inout T) -> Void) { lock.withLock { body(&value) } }
}

extension SemanticIndexV2ChunkingAndQueryTests {
    @Test("Text records pack whole NLTokenizer sentences inside the body budget beside the header prefix")
    func textRecordsPackWholeSentences() {
        let sentences = (1...30).map { "Sentence number \($0) covers the harbor schedule." }
        let header = "from: Facilities"
        let slices = SemanticDocumentChunker.chunkTextRecord(
            domain: .memos, accountScope: "work", sourceID: "memo-101", updatedAt: 1, title: "Harbor",
            headerPrefix: header, body: sentences.joined(separator: " "), maxChunkChars: 300
        )
        let budget = 300 - header.count - 1
        let bodies = slices.map { String($0.text.dropFirst(header.count + 1)) }
        #expect(slices.count > 1)
        #expect(slices.allSatisfy { $0.text.hasPrefix(header + "\n") })
        #expect(bodies.allSatisfy { $0.count <= budget && $0.hasPrefix("Sentence") && $0.hasSuffix(".") })
        #expect(bodies.joined(separator: " ") == sentences.joined(separator: " "))
    }

    @Test("An oversized unpunctuated sentence falls back to character windows and header-only text stays one slice")
    func oversizedSentenceAndHeaderOnlyFallbacks() {
        let run = String(repeating: "word ", count: 400).trimmingCharacters(in: .whitespaces)
        let windows = SemanticDocumentChunker.chunkTextRecord(
            domain: .memos, sourceID: "memo-1", updatedAt: 1, title: nil, body: run, maxChunkChars: 300
        )
        #expect(windows.count >= 6)
        #expect(windows.allSatisfy { $0.text.count <= 300 })
        #expect(windows.map(\.text).joined(separator: " ") == run)

        let headerOnly = SemanticDocumentChunker.chunkTextRecord(
            domain: .memos, sourceID: "memo-102", updatedAt: 1, title: "Subject", headerPrefix: "from: Desk", body: "  "
        )
        #expect(headerOnly.map(\.text) == ["from: Desk"])
        #expect(headerOnly.first?.chunkID == "")
    }

    @Test("Timed transcript segments keep their character windows and spans")
    func timedSegmentsKeepWindows() {
        let segments = (0..<3).map { index in
            SemanticTimedSegment(
                startOffset: Int64(index * 10), endOffset: Int64(index * 10 + 9),
                text: String(repeating: "s\(index) ", count: 130).trimmingCharacters(in: .whitespaces)
            )
        }
        let slices = SemanticDocumentChunker.chunkTimedSegments(
            sourceID: "memo-1", updatedAt: 1, title: nil, baseEpoch: 1_000, segments: segments
        )
        #expect(slices.map(\.spanStart) == [1_000, 1_020])
        #expect(slices.map(\.spanEnd) == [1_019, 1_029])
        #expect(slices.first?.text == segments[0].text + " " + segments[1].text)
    }
}
