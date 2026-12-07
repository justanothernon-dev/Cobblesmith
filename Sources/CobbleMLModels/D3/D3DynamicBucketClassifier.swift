import CoreML
import Foundation
import SmithCore
import SmithMLContract

public enum D3BucketID: String, Codable, Sendable, CaseIterable, Hashable {
    case e256 = "E256"
    case e640 = "E640"
    case e1536 = "E1536"
    case p320 = "P320"
    case p1536 = "P1536"
    case p3072 = "P3072"

    public var isTextBucket: Bool {
        switch self {
        case .e256, .e640, .e1536: true
        case .p320, .p1536, .p3072: false
        }
    }

    public var maxTokens: Int? {
        switch self {
        case .e256: 256
        case .e640: 640
        case .e1536: 1_536
        case .p320, .p1536, .p3072: nil
        }
    }
}

public protocol D3BucketInstance: Sendable {
    var bucketID: D3BucketID { get }
    func evaluate(kind: ClassifySchemaKind, optionKeys: [String]) async throws -> [String: Double]
}

public actor D3DynamicBucketRuntime {
    public static let preferredComputeUnits: MLComputeUnits = .cpuAndGPU

    public init(
        modelRevision: String = "31d0a53b",
        idleTimeout: Duration = .seconds(300),
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        loadBucket: @escaping @Sendable (D3BucketID) async throws -> any D3BucketInstance
    ) {
        _ = (modelRevision, idleTimeout, now, loadBucket)
    }

    public var loadedBucketIDs: Set<D3BucketID> {
        []
    }

    public func evictExpiredBuckets() {
    }

    public func classifyText(
        tokenCount: Int,
        kind: ClassifySchemaKind,
        optionKeys: [String]
    ) async throws -> ClassifyResult {
        _ = (tokenCount, kind, optionKeys)
        throw SmithError(code: "not_implemented", message: "D3DynamicBucketRuntime.classifyText pending Slice 7")
    }
}
