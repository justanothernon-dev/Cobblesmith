import CobbleMLRuntime
import Foundation
import SmithCore
import Synchronization
import SmithMLContract
import Testing

@Suite("Decision 3.0 idle bucket limits")
struct D3IdleBucketTests {
    @Test("An image keeps its vision bucket when a new text bucket displaces the previous one")
    func retainsOneOfEachKind() async throws {
        let runtime = D3DynamicBucketRuntime { IdleTestBucket(bucketID: $0) }
        for id: D3BucketID in [.p320, .e256, .e640] {
            _ = try await runtime.bucket(id)
        }
        #expect(await runtime.loadedBucketIDs == [.p320, .e640])
    }

    @Test("LRU uses the latest release even if all releases have the same clock timestamp")
    func evictsLeastRecentlyUsedPeer() async throws {
        let instant = ContinuousClock.now
        let runtime = D3DynamicBucketRuntime(
            maxIdleBuckets: 2, now: { instant }, loadBucket: { IdleTestBucket(bucketID: $0) }
        )
        for id: D3BucketID in [.e256, .e640, .p320, .e256, .e1536] {
            _ = try await runtime.bucket(id)
        }
        #expect(await runtime.loadedBucketIDs == [.p320, .e256, .e1536])
    }

    @Test("Expiry and LRU leave overlapping predictions alone until the final user releases the bucket")
    func overlappingPredictionsSurviveEviction() async throws {
        let clock = Mutex(ContinuousClock.now)
        let first = PredictionGate()
        let second = PredictionGate()
        let runtime = D3DynamicBucketRuntime(
            now: { clock.withLock { $0 } },
            loadBucket: { WaitingBucket(bucketID: $0, first: first, second: second) }
        )
        let one = Task { try await runtime.classifyText(tokenCount: 1, kind: .choice, optionKeys: ["first"]) }
        await first.waitForEntry()
        let two = Task { try await runtime.classifyText(tokenCount: 1, kind: .choice, optionKeys: ["second"]) }
        await second.waitForEntry()

        _ = try await runtime.bucket(.e640)
        clock.withLock { $0 += .seconds(300) }
        await runtime.evictExpiredBuckets()
        #expect(await runtime.bucketIdleTimes == [.e256: .zero])

        first.resume()
        await #expect(throws: CancellationError.self) { try await one.value }
        _ = try await runtime.bucket(.e640)
        _ = try await runtime.bucket(.e1536)
        #expect(await runtime.loadedBucketIDs == [.e256, .e1536])
        clock.withLock { $0 += .seconds(300) }
        await runtime.evictExpiredBuckets()
        #expect(await runtime.bucketIdleTimes == [.e256: .zero])

        second.resume()
        _ = try await two.value
        clock.withLock { $0 += .seconds(299) }
        await runtime.evictExpiredBuckets()
        #expect(await runtime.bucketIdleTimes == [.e256: .seconds(299)])
        clock.withLock { $0 += .seconds(1) }
        await runtime.evictExpiredBuckets()
        #expect(await runtime.loadedBucketIDs.isEmpty)
    }

    @Test("Configuration sets the per-kind cap, including zero to release on completion")
    func configuredLimit() async throws {
        func limit(_ value: String) throws -> Int {
            let config = try JSONDecoder().decode(SmithConfig.self, from: Data(value.utf8))
            return try D3DynamicBucketRuntime.maxIdleBuckets(configuredIn: config)
        }
        #expect(try limit("{}") == 1)
        #expect(try limit(#"{"ml":{"d3MaxIdleBuckets":2}}"#) == 2)
        for invalid in ["-1", #""two""#] {
            let error = #expect(throws: SmithError.self) { try limit(#"{"ml":{"d3MaxIdleBuckets":\#(invalid)}}"#) }
            #expect(error?.code == "invalid_config")
        }
        let cap = try limit(#"{"ml":{"d3MaxIdleBuckets":0}}"#)
        let runtime = D3DynamicBucketRuntime(maxIdleBuckets: cap) { IdleTestBucket(bucketID: $0) }
        _ = try await runtime.bucket(.p320)
        #expect(await runtime.loadedBucketIDs.isEmpty)
    }
}

private struct IdleTestBucket: D3BucketInstance {
    let bucketID: D3BucketID

    func evaluate(kind: ClassifySchemaKind, optionKeys: [String]) async throws -> [String: Double] {
        ["yes": 1]
    }
}

private struct PredictionGate: Sendable {
    private let entered = AsyncStream<Void>.makeStream()
    private let release = AsyncStream<Void>.makeStream()

    func waitForEntry() async {
        for await _ in entered.stream { return }
    }

    func hold() async {
        entered.continuation.yield()
        for await _ in release.stream { return }
    }

    func resume() { release.continuation.yield() }
}

private struct WaitingBucket: D3BucketInstance {
    let bucketID: D3BucketID
    let first: PredictionGate
    let second: PredictionGate

    func evaluate(kind: ClassifySchemaKind, optionKeys: [String]) async throws -> [String: Double] {
        if optionKeys == ["first"] {
            await first.hold()
            throw CancellationError()
        }
        await second.hold()
        return ["second": 1]
    }
}
