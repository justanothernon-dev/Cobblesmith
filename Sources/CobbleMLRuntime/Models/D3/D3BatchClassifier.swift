import Foundation
import SmithCore
import SmithMLContract

/// The buckets one request will run on, known before any bucket loads.
public struct D3BucketPlan: Sendable, Equatable {
    public let vision: D3BucketID?
    public let text: D3BucketID

    public init(vision: D3BucketID? = nil, text: D3BucketID) {
        self.vision = vision
        self.text = text
    }

    /// Text-only requests first, then images by vision bucket; the shortest text bucket first within each.
    fileprivate var rank: Int {
        let visionRank = vision.flatMap(D3BucketID.visionBuckets.firstIndex(of:)).map { $0 + 1 } ?? 0
        return visionRank * D3BucketID.textBuckets.count + (D3BucketID.textBuckets.firstIndex(of: text) ?? 0)
    }
}

public struct D3PreparedRequest: Sendable {
    public let request: D3ClassifyRequest
    public let plan: D3BucketPlan
    public let tokenIDs: [Int]

    public init(request: D3ClassifyRequest, plan: D3BucketPlan, tokenIDs: [Int]) {
        self.request = request
        self.plan = plan
        self.tokenIDs = tokenIDs
    }
}

/// What a batch needs from a classifier: `D3MiniClassifier`, or a stand-in under test.
public protocol D3BatchBackend: Sendable {
    func prepare(_ request: D3ClassifyRequest) async throws -> D3PreparedRequest
    func classify(_ prepared: D3PreparedRequest) async throws -> ClassifyResult
}

/// Runs every line of one `--jsonl` batch on one classifier.
public enum D3BatchClassifier {
    /// Answers in input order, running the items grouped by bucket. A line that cannot run gets an inline
    /// error and the rest continue. `load` is not called when no line can run; its failure fails the batch.
    public static func classify(
        _ lines: [ClassifyBatchLine],
        relativeTo cwd: String,
        load: () async throws -> any D3BatchBackend
    ) async throws -> [ClassifyBatchResultItem] {
        var answers = [ClassifyBatchResultItem?](repeating: nil, count: lines.count)
        var runnable: [(index: Int, request: D3ClassifyRequest)] = []
        for (index, line) in lines.enumerated() {
            do {
                runnable.append((index, try request(for: line.item.get(), relativeTo: cwd)))
            } catch {
                answers[index] = ClassifyBatchResultItem(id: line.id, error: error)
            }
        }
        if !runnable.isEmpty {
            let backend = try await load()
            var planned: [Planned] = []
            for (index, request) in runnable {
                do {
                    planned.append(Planned(index: index, prepared: try await backend.prepare(request)))
                } catch {
                    answers[index] = ClassifyBatchResultItem(id: lines[index].id, error: error)
                }
            }
            planned.sort { ($0.prepared.plan.rank, $0.index) < ($1.prepared.plan.rank, $1.index) }
            for next in planned {
                let id = lines[next.index].id
                do {
                    let result = try await backend.classify(next.prepared)
                    answers[next.index] = ClassifyBatchResultItem(id: id, result: result)
                } catch {
                    answers[next.index] = ClassifyBatchResultItem(id: id, error: error)
                }
            }
        }
        return answers.compactMap { $0 }
    }

    private struct Planned {
        let index: Int
        let prepared: D3PreparedRequest
    }

    /// The batch as one page, which exits 5 when any line carries an error.
    public static func render(_ items: [ClassifyBatchResultItem]) throws -> PermissionHostOneShotResult {
        try SmithRenderer.renderList(
            SmithPage(results: items, hasBatchPartialFailure: items.contains { $0.error != nil })
        )
    }

    private static func request(for item: ClassifyBatchItem, relativeTo cwd: String) throws -> D3ClassifyRequest {
        let imageURL = try item.imagePath.map { path in
            let url = URL(fileURLWithPath: SmithPaths.resolvePath(path, relativeTo: cwd))
            // Only a regular file: reading a pipe or device would stall the whole batch.
            let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else {
                throw SmithError(
                    code: "image_unreadable",
                    message: "Could not read an image at \(url.path).",
                    exitCode: .usageError
                )
            }
            return url
        }
        return D3ClassifyRequest(options: item.options, question: item.question, text: item.text, imageURL: imageURL)
    }
}
