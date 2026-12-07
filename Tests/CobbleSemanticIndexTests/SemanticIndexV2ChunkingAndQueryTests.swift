import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract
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
            planSlice: { _, _ in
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

    @Test("Multi-slice Email deduplicates to its strongest slice score and notFound tombstones every slice")
    func multiSliceEmailDeduplicatesAndTombstonesCleanly() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("semantic-index.sqlite")

        let longBody = String(repeating: "intro paragraph words ", count: 90)
            + "\nCRITICAL ROOF INSPECTION ESTIMATE $1,450\n"
            + String(repeating: "closing legal footer text ", count: 90)
        let slices = SemanticDocumentChunker.chunkTextRecord(
            domain: .mail, accountScope: "work", sourceID: "V10:900",
            updatedAt: 1_790_000_000, title: "Building Maintenance",
            headerPrefix: "from: Facilities", body: longBody, maxChunkChars: 900
        )
        #expect(slices.count >= 3)
        #expect(slices[0].chunkID.isEmpty)
        #expect(slices[1].chunkID == "1")

        let sync = SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { domain, _ in domain == .mail ? slices : [] },
            embedTexts: { texts in
                let vectors = texts.map { $0.contains("ROOF INSPECTION") ? Self.axis(0) : Self.axis(2) }
                return EmbeddedTextBatch(modelID: "model-v3", vectors: vectors, promptTokens: texts.count * 10)
            }
        )
        let status = try await sync.sync(requestedDomains: [.mail])
        #expect(status.domainCounts == ["mail": 1])
        #expect(status.totalVectors == slices.count)
        let indexed = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: .mail, account: "work", at: indexURL)
        #expect(indexed["V10:900"] == 1_790_000_000)

        let query = SemanticIndexQueryService(
            databaseURL: indexURL,
            embedQuery: { _ in EmbeddedTextBatch(modelID: "model-v3", vectors: [Self.axis(0)], promptTokens: 4) },
            hydrate: { .found(.object(["emailId": .string($0.sourceID)])) }
        )
        let hits = try await query.search(query: "roof estimate", requestedDomains: [.mail])
        #expect(hits.results.count == 1)
        #expect(abs((hits.results.first?.score ?? 0) - 1.0) < 1e-5)

        let tombstoning = SemanticIndexQueryService(
            databaseURL: indexURL,
            embedQuery: { _ in EmbeddedTextBatch(modelID: "model-v3", vectors: [Self.axis(0)], promptTokens: 4) },
            hydrate: { _ in .notFound }
        )
        let gone = try await tombstoning.search(query: "roof estimate", requestedDomains: [.mail])
        #expect(gone.results.isEmpty)
        #expect(try SemanticIndexDatabase.inspectStatus(at: indexURL).totalVectors == 0)
    }

    @Test("needsAutoSync skips uninitialized index, fires past 15m, and default sync soft-skips blocked domains")
    func autoSyncGateAndSoftSkipOnDefaultSync() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("semantic-index.sqlite")
        let baseNow = Date(timeIntervalSince1970: 1_796_650_000)

        #expect(try !SemanticIndexDatabase.needsAutoSync(domains: [.mail], at: indexURL, now: baseNow))
        #expect(try SemanticIndexDatabase.syncedDomains(at: indexURL).isEmpty)

        let sync = SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { domain, _ in
                if domain == .contacts {
                    throw SmithError(
                        code: "contacts_permission_required",
                        message: "Contacts access is not determined.",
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
        #expect(status.domainCounts.count == 6)
        #expect(status.domainCounts["contacts"] == nil)
        #expect(status.warning?.contains("Skipped contacts") == true)
        #expect(try !SemanticIndexDatabase.syncedDomains(at: indexURL).contains(.contacts))
        #expect(try SemanticIndexDatabase.syncedDomains(at: indexURL).count == 6)

        await #expect(throws: SmithError.self) {
            _ = try await sync.sync(requestedDomains: [.contacts], now: baseNow)
        }

        #expect(try !SemanticIndexDatabase.needsAutoSync(
            domains: [.mail, .messages], at: indexURL, now: baseNow.addingTimeInterval(10 * 60)
        ))
        #expect(try SemanticIndexDatabase.needsAutoSync(
            domains: [.mail, .messages], at: indexURL, now: baseNow.addingTimeInterval(16 * 60)
        ))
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
        for required in ["name: search", "cobble search", "cobble classify", "Semantic Index", "Scope Token"] {
            #expect(skillText.contains(required), "Missing \(required) in skills/search/SKILL.md")
        }
        let agentsText = try String(contentsOf: repoRoot.appendingPathComponent("AGENTS.md"), encoding: .utf8)
        #expect(agentsText.contains("skills/search/"))
        for domainSkill in ["mail", "texting", "calendar", "reminders", "contacts", "photos", "transcribe"] {
            let text = try String(
                contentsOf: repoRoot.appendingPathComponent("skills/\(domainSkill)/SKILL.md"), encoding: .utf8
            )
            #expect(text.contains("skills/search"), "Missing skills/search pointer in skills/\(domainSkill)/SKILL.md")
        }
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
            fetchDocuments: { domain, _ in domain == .messages ? chunks : [] },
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
