import Foundation
import SmithCore
import Testing

@Suite("Core Foundation Unit Tests")
struct CoreFoundationUnitTests {
    @Test("Foundation encoding preserves zero numbers and omits absent flags")
    func encoderPreservesZeroNumbers() throws {
        struct MetricItem: Codable, Sendable {
            let id: String
            let unreadCount: Int
            let score: Double
            let isMuted: Bool?
            let isPinned: Bool
        }

        let item = MetricItem(
            id: "conv-1",
            unreadCount: 0,
            score: 0.0,
            isMuted: nil,
            isPinned: true
        )
        let data = try JSONEncoder().encode(item)
        let first = try JSONSerialization.jsonObject(with: data) as? [String: Any]

        #expect(first?["unreadCount"] as? Int == 0)
        #expect(first?["score"] as? Double == 0.0)
        #expect(first?["isMuted"] == nil)
        #expect(first?["isPinned"] as? Bool == true)
    }

    @Test("Fatal errors preserve structured candidates, empty handles, and meaningful retrySafe false")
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

        let data = SmithRenderer.renderError(err).stdout
        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let errObj = raw?["error"] as? [String: Any]
        let encodedCandidates = errObj?["candidates"] as? [[String: Any]]

        #expect(errObj?["code"] as? String == "ambiguous_target")
        #expect(errObj?["nextCommand"] as? String == "cobble messages send --to +14155550111")
        #expect(errObj?["retrySafe"] as? Bool == false)
        #expect(encodedCandidates?.count == 2)
        #expect(encodedCandidates?[0]["handles"] as? [String] == ["+14155550111"])
        #expect((encodedCandidates?[1]["handles"] as? [String])?.isEmpty == true)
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
}
