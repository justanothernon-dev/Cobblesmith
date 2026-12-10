import CobbleMLRuntime
import Foundation
import SmithCore
import SmithMLContract
import Testing

@Suite("Decision 3.0 mini bucket selection, coalescing, and idle settings")
struct D3BucketSelectionTests {
    @Test("Text prompts pick the smallest bucket that holds them and fail above 1,536 tokens")
    func textBucketBoundaries() throws {
        #expect(try D3BucketID.textBucket(forTokens: 1) == .e256)
        #expect(try D3BucketID.textBucket(forTokens: 256) == .e256)
        #expect(try D3BucketID.textBucket(forTokens: 257) == .e640)
        #expect(try D3BucketID.textBucket(forTokens: 640) == .e640)
        #expect(try D3BucketID.textBucket(forTokens: 1_536) == .e1536)
        let error = #expect(throws: SmithError.self) { try D3BucketID.textBucket(forTokens: 1_537) }
        #expect(error?.code == "input_too_long")
        #expect(error?.exitCode == .usageError)
    }

    @Test("Images pick P320, P1536, or P3072 by patch count, fail above 3,072, and load only that bucket")
    func visionBucketSelection() async throws {
        #expect(try D3BucketID.visionBucket(forPatches: 320) == .p320)
        #expect(try D3BucketID.visionBucket(forPatches: 321) == .p1536)
        #expect(try D3BucketID.visionBucket(forPatches: 1_536) == .p1536)
        #expect(try D3BucketID.visionBucket(forPatches: 1_537) == .p3072)
        #expect(try D3BucketID.visionBucket(forPatches: 3_072) == .p3072)
        let error = #expect(throws: SmithError.self) { try D3BucketID.visionBucket(forPatches: 3_073) }
        #expect(error?.code == "input_too_long")
        #expect(D3BucketID.p320.compiledModelName == "vision_P320.mlmodelc")
        #expect(D3BucketID.e640.compiledModelName == "d3_E640.mlmodelc")

        let log = LoadLog()
        let runtime = D3DynamicBucketRuntime(loadBucket: { bucketID in
            log.record(bucketID)
            return FixedBucket(bucketID: bucketID)
        })
        let bucket = try await runtime.bucket(D3BucketID.visionBucket(forPatches: 900))
        #expect(bucket.bucketID == .p1536)
        #expect(await runtime.loadedBucketIDs == [.p1536])
        #expect(log.items == [.p1536])
    }

    @Test("Concurrent requests for one bucket share a single load")
    func concurrentLoadsCoalesce() async throws {
        let log = LoadLog()
        let runtime = D3DynamicBucketRuntime(loadBucket: { bucketID in
            log.record(bucketID)
            try await Task.sleep(for: .milliseconds(200))
            return FixedBucket(bucketID: bucketID)
        })
        let buckets = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    try await runtime.classifyText(tokenCount: 120, kind: .choice, optionKeys: ["a", "b"]).bucket ?? ""
                }
            }
            return try await group.reduce(into: [String]()) { $0.append($1) }
        }
        #expect(buckets == Array(repeating: "E256", count: 8))
        #expect(log.items == [.e256])
    }

    @Test("A failed bucket load is retried by the next request")
    func failedLoadIsRetried() async throws {
        let log = LoadLog()
        let runtime = D3DynamicBucketRuntime(loadBucket: { bucketID in
            log.record(bucketID)
            if log.items.count == 1 { throw SmithError(code: "model_asset_invalid", message: "first load fails") }
            return FixedBucket(bucketID: bucketID)
        })
        await #expect(throws: SmithError.self) {
            _ = try await runtime.classifyText(tokenCount: 10, kind: .noul, optionKeys: ["no", "yes"])
        }
        let answer = try await runtime.classifyText(tokenCount: 10, kind: .noul, optionKeys: ["no", "yes"])
        #expect(answer.winner == "no")
        #expect(log.items == [.e256, .e256])
    }

    @Test("Using a bucket restarts its idle clock while untouched buckets still evict")
    func useKeepsBucketLoaded() async throws {
        let clock = ManualClock()
        let runtime = D3DynamicBucketRuntime(
            idleTimeout: .seconds(300), now: { clock.now }, loadBucket: { FixedBucket(bucketID: $0) }
        )
        _ = try await runtime.classifyText(tokenCount: 100, kind: .choice, optionKeys: ["a", "b"])
        _ = try await runtime.classifyText(tokenCount: 600, kind: .choice, optionKeys: ["a", "b"])
        clock.advance(by: .seconds(200))
        _ = try await runtime.classifyText(tokenCount: 100, kind: .choice, optionKeys: ["a", "b"])
        clock.advance(by: .seconds(100))
        await runtime.evictExpiredBuckets()
        #expect(await runtime.loadedBucketIDs == [.e256])
        clock.advance(by: .seconds(200))
        await runtime.evictExpiredBuckets()
        #expect(await runtime.loadedBucketIDs.isEmpty)
    }

    @Test("The answer names the most probable option, the first in option order on a tie")
    func resultPicksTopOption() async throws {
        let runtime = D3DynamicBucketRuntime(loadBucket: { bucketID in
            FixedBucket(bucketID: bucketID, answer: ["low": 0.2, "medium": 0.4, "high": 0.4])
        })
        let score = try await runtime.classifyText(tokenCount: 50, kind: .score, optionKeys: ["low", "medium", "high"])
        #expect(score.kind == .score)
        #expect(score.winner == "medium")
        #expect(score.probability == 0.4)
        #expect(score.modelRevision == "31d0a53b")
    }

    @Test("ml.d3BucketIdleTimeout reads durations and never, defaults to five minutes, and rejects bad values")
    func idleTimeoutSetting() throws {
        func config(_ json: String) throws -> SmithConfig {
            try JSONDecoder().decode(SmithConfig.self, from: Data(json.utf8))
        }
        #expect(try D3DynamicBucketRuntime.idleTimeout(configuredIn: config("{}")) == .seconds(300))
        let twoMinutes = try config(#"{"ml":{"d3BucketIdleTimeout":"2m"}}"#)
        #expect(try D3DynamicBucketRuntime.idleTimeout(configuredIn: twoMinutes) == .seconds(120))
        let never = try config(#"{"ml":{"d3BucketIdleTimeout":"never"}}"#)
        #expect(try D3DynamicBucketRuntime.idleTimeout(configuredIn: never) > .seconds(86_400 * 365))
        let invalid = try config(#"{"ml":{"d3BucketIdleTimeout":"soon"}}"#)
        let error = #expect(throws: SmithError.self) { try D3DynamicBucketRuntime.idleTimeout(configuredIn: invalid) }
        #expect(error?.code == "invalid_config")
    }
}

private final class LoadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [D3BucketID] = []

    var items: [D3BucketID] { lock.withLock { storage } }

    func record(_ bucketID: D3BucketID) { lock.withLock { storage.append(bucketID) } }
}

private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: ContinuousClock.Instant = .now

    var now: ContinuousClock.Instant { lock.withLock { instant } }

    func advance(by duration: Duration) { lock.withLock { instant = instant.advanced(by: duration) } }
}

/// Answers every question with fixed probabilities, or the first option at 0.9 when none are given.
private struct FixedBucket: D3BucketInstance {
    let bucketID: D3BucketID
    var answer: [String: Double]?

    func evaluate(kind: ClassifySchemaKind, optionKeys: [String]) async throws -> [String: Double] {
        if let answer { return answer }
        let rest = 0.1 / Double(max(optionKeys.count - 1, 1))
        return Dictionary(uniqueKeysWithValues: optionKeys.enumerated().map { ($1, $0 == 0 ? 0.9 : rest) })
    }
}
