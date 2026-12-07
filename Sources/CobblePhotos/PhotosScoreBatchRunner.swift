import Foundation
import SmithCore

/// Runs `cobble photos score` one bounded batch of Media Assets at a time. Each batch gets a fresh owner-only
/// (`0700`) temporary directory for its previews, which is removed when the batch ends, whether it succeeded
/// or failed, before the next batch starts. So at most one batch of previews is ever on disk.
public struct PhotosScoreBatchRunner: Sendable {
    public static let defaultBatchSize = 32
    public static let directoryPrefix = "cobble-photos-score-"

    public let batchSize: Int
    public let temporaryRoot: URL

    public init(
        batchSize: Int = Self.defaultBatchSize,
        temporaryRoot: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    ) {
        self.batchSize = max(1, batchSize)
        self.temporaryRoot = temporaryRoot
    }

    /// Calls `batch` for each run of at most `batchSize` IDs, in order, with that batch's own directory, and
    /// returns every batch's items in order. The first failure stops the run after its directory is removed.
    public func run<Item>(
        ids: [String],
        batch: (_ ids: [String], _ directory: URL) async throws -> [Item]
    ) async throws -> [Item] {
        var items: [Item] = []
        var start = ids.startIndex
        while start < ids.endIndex {
            try Task.checkCancellation()
            let end = min(start + batchSize, ids.endIndex)
            let directory = try makeBatchDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            items += try await batch(Array(ids[start..<end]), directory)
            start = end
        }
        return items
    }

    private func makeBatchDirectory() throws -> URL {
        let directory = temporaryRoot.appendingPathComponent(
            Self.directoryPrefix + UUID().uuidString, isDirectory: true
        )
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw SmithError(
                code: "score_staging_failed",
                message: "Could not create a private preview directory: \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        return directory
    }
}
