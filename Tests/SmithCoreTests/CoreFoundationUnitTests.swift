import Foundation
import SmithCore
import Testing

@Suite("Core Foundation Unit Tests")
struct CoreFoundationUnitTests {
    @Test("JSON compaction preserves zero numbers while omitting false booleans")
    func jsonCompactionPreservesZeroNumbers() throws {
        struct MetricItem: Codable, Sendable {
            let id: String
            let unreadCount: Int
            let score: Double
            let isMuted: Bool
            let isPinned: Bool
        }

        let item = MetricItem(
            id: "conv-1",
            unreadCount: 0,
            score: 0.0,
            isMuted: false,
            isPinned: true
        )
        let envelope = SmithResponseEnvelope(
            meta: SmithMeta(command: "conversations.list", partialFailure: false),
            results: [item]
        )

        let data = try SmithJSON.encode(envelope)
        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let meta = raw?["meta"] as? [String: Any]
        let first = (raw?["results"] as? [[String: Any]])?.first

        #expect(meta?["partialFailure"] == nil)
        #expect(first?["unreadCount"] as? Int == 0)
        #expect(first?["score"] as? Double == 0.0)
        #expect(first?["isMuted"] == nil)
        #expect(first?["isPinned"] as? Bool == true)
    }

    @Test("Error envelope includes structured candidates and nextCommand while compacting empty handles")
    func errorEnvelopeEncodesCandidatesAndNextCommand() throws {
        let candidates = [
            SmithCandidate(id: "card-1", displayName: "Jordan Taylor", handles: ["+14155550111"]),
            SmithCandidate(id: "card-2", displayName: "Jordan Taylor", handles: [])
        ]
        let err = SmithError(
            code: "ambiguous_target",
            message: "Multiple Contact Cards match the query.",
            exitCode: .ambiguousTarget,
            nextCommand: "cobble messages send --to +14155550111",
            candidates: candidates
        )

        let data = try SmithJSON.encode(SmithErrorEnvelope(error: err))
        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let errObj = raw?["error"] as? [String: Any]
        let encodedCandidates = errObj?["candidates"] as? [[String: Any]]

        #expect(errObj?["code"] as? String == "ambiguous_target")
        #expect(errObj?["nextCommand"] as? String == "cobble messages send --to +14155550111")
        #expect(errObj?["retrySafe"] == nil)
        #expect(encodedCandidates?.count == 2)
        #expect(encodedCandidates?[0]["handles"] as? [String] == ["+14155550111"])
        #expect(encodedCandidates?[1]["handles"] == nil)
    }

    @Test("Config loader fills defaults for partial JSON and reports invalid_config on malformed JSON")
    func configLoaderHandlesPartialJsonAndErrorCode() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-unit-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let partialURL = tempDir.appendingPathComponent("partial.json")
        try Data(#"{"direct": true}"#.utf8).write(to: partialURL)
        let loaded = try SmithConfigLoader.load(from: partialURL)
        #expect(loaded.direct == true)
        #expect(loaded.writeHostIdleSeconds == SmithConfig.default.writeHostIdleSeconds)

        let unchanged = loaded.applyingOverrides()
        #expect(unchanged == loaded)

        let badURL = tempDir.appendingPathComponent("bad.json")
        try Data("not json".utf8).write(to: badURL)
        do {
            _ = try SmithConfigLoader.load(from: badURL)
            Issue.record("Expected invalid_config error")
        } catch let error as SmithError {
            #expect(error.code == "invalid_config")
            #expect(error.exitCode == .usageError)
        }
    }

    @Test("Key-path deduplication preserves first-seen order")
    func keyPathDeduplicationPreservesOrder() {
        struct HandleRecord: Equatable {
            let handle: String
            let label: String
        }

        let input = [
            HandleRecord(handle: "a@example.com", label: "First A"),
            HandleRecord(handle: "b@example.com", label: "First B"),
            HandleRecord(handle: "a@example.com", label: "Second A")
        ]

        let result = SmithDeduplication.deduplicate(input, by: \.handle)
        #expect(result == [
            HandleRecord(handle: "a@example.com", label: "First A"),
            HandleRecord(handle: "b@example.com", label: "First B")
        ])
    }

    @Test("Phone number normalization formats E.164 and rejects invalid input")
    func phoneNumberNormalization() {
        #expect(SmithCore.canParseSamplePhoneNumber("+1 (415) 555-2671") == "+14155552671")
        #expect(SmithCore.canParseSamplePhoneNumber("not-a-phone-number") == nil)
    }
}
