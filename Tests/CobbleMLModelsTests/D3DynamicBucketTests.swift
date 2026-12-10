import CobbleMLRuntime
import CoreML
import Foundation
import SmithCore
import SmithMLContract
import Testing

@Suite("Dynamic D3 Bucket Loading and Idle Eviction")
struct D3DynamicBucketTests {
    @Test("S-14: Dynamic D3 loads only matching text bucket, rejects > E1536, and evicts after 5-minute idle clock")
    func dynamicBucketLoadsOnlyRequestedSizeAndEvictsAfterIdleTimeout() async throws {
        #expect(D3DynamicBucketRuntime.preferredComputeUnits == .cpuAndGPU)

        let clock = EditableClock()
        let loadHistory = BucketLog()
        let runtime = D3DynamicBucketRuntime(
            modelRevision: "31d0a53b",
            idleTimeout: .seconds(300),
            maxIdleBuckets: 2,
            now: { clock.now },
            loadBucket: { bucketID in
                loadHistory.record(bucketID)
                return StubD3BucketInstance(bucketID: bucketID)
            }
        )

        let shortAnswer = try await runtime.classifyText(
            tokenCount: 200,
            kind: .choice,
            optionKeys: ["receipt", "note"]
        )
        #expect(shortAnswer.bucket == "E256")
        #expect(shortAnswer.winner == "receipt")
        #expect(await runtime.loadedBucketIDs == [.e256])
        #expect(loadHistory.items == [.e256])

        let mediumAnswer = try await runtime.classifyText(
            tokenCount: 400,
            kind: .choice,
            optionKeys: ["receipt", "note"]
        )
        #expect(mediumAnswer.bucket == "E640")
        #expect(await runtime.loadedBucketIDs == [.e256, .e640])
        #expect(loadHistory.items == [.e256, .e640])

        do {
            _ = try await runtime.classifyText(
                tokenCount: 1_600,
                kind: .choice,
                optionKeys: ["receipt", "note"]
            )
            Issue.record("Expected >1536 tokens to fail with input_too_long")
        } catch let error as SmithError {
            #expect(error.code == "input_too_long")
        }
        #expect(loadHistory.items == [.e256, .e640])

        clock.advance(by: .seconds(301))
        await runtime.evictExpiredBuckets()
        #expect(await runtime.loadedBucketIDs.isEmpty)
    }
}

private final class EditableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: ContinuousClock.Instant = .now

    var now: ContinuousClock.Instant {
        lock.withLock { instant }
    }

    func advance(by duration: Duration) {
        lock.withLock { instant = instant.advanced(by: duration) }
    }
}

private final class BucketLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [D3BucketID] = []

    var items: [D3BucketID] {
        lock.withLock { storage }
    }

    func record(_ bucket: D3BucketID) {
        lock.withLock { storage.append(bucket) }
    }
}

private struct StubD3BucketInstance: D3BucketInstance {
    let bucketID: D3BucketID

    func evaluate(kind: ClassifySchemaKind, optionKeys: [String]) async throws -> [String: Double] {
        _ = kind
        var result: [String: Double] = [:]
        for (idx, key) in optionKeys.enumerated() {
            result[key] = idx == 0 ? 0.85 : 0.15 / Double(max(optionKeys.count - 1, 1))
        }
        return result
    }
}
