import Foundation
import ImageIO
import SmithCore
import SmithMLContract

/// All initial loads and predictions use the listener's compute lane. Health and eviction stay independent.
actor ListenerClassifier {
    private let lane: SerialExecutionLane
    private let load: @Sendable () async throws -> any WarmD3Classifying
    private var backend: (any WarmD3Classifying)?

    init(lane: SerialExecutionLane, load: @escaping @Sendable () async throws -> any WarmD3Classifying) {
        self.lane = lane
        self.load = load
    }

    var bucketIdleTimes: [D3BucketID: Duration] {
        get async { await backend?.bucketIdleTimes ?? [:] }
    }

    func evictExpiredBuckets() async {
        await backend?.evictExpiredBuckets()
    }

    func classify(_ request: D3ClassifyRequest, image: CGImage?, offline: Bool) async throws -> ClassifyResult {
        try await lane.run {
            try await D3MiniClassifier.$requestIsOffline.withValue(offline) {
                try await self.model().classify(request, image: image)
            }
        }
    }

    private func model() async throws -> any WarmD3Classifying {
        if let backend { return backend }
        do {
            let model = try await load()
            backend = model
            return model
        } catch {
            throw LoadFailure(cause: error)
        }
    }

    /// Loading shared assets fails the entire request. Prediction failures belong to individual items.
    struct LoadFailure: Error {
        let cause: any Error
    }
}

extension ListenerClassifier {
    func batch(_ request: ListenerClassifyRequest, images: [Data]) async throws -> [ClassifyBatchResultItem] {
        guard (1...ClassifyBatchInput.maxItems).contains(request.items.count),
              request.items.allSatisfy({ item in item.imageIndex.map(images.indices.contains) ?? true }) else {
            throw ModelListenerXPC.invalidMessage
        }
        var results = [ClassifyBatchResultItem?](repeating: nil, count: request.items.count)
        let ordered = request.items.enumerated().sorted {
            ($0.element.imageIndex != nil ? 1 : 0, $0.element.text.utf8.count, $0.offset) <
                ($1.element.imageIndex != nil ? 1 : 0, $1.element.text.utf8.count, $1.offset)
        }
        for (index, item) in ordered {
            try Task.checkCancellation()
            do {
                let image = try item.imageIndex.map { try UprightImageLoader.decode(images[$0]) }
                let options = try item.options()
                let result = try await classify(.init(options: options, question: item.question, text: item.text),
                                                image: image, offline: request.offline)
                results[index] = .init(id: item.id, result: result)
            } catch let failure as LoadFailure {
                throw failure.cause
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if request.singleItem == true { throw error }
                results[index] = .init(id: item.id, error: error)
            }
        }
        return results.compactMap { $0 }
    }
}
