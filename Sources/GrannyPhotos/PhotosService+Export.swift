import Foundation
import GrannyCore

extension PhotosService {
    public func export(_ request: PhotosExportRequest) async throws -> PhotosOutput<PhotoExportReceipt> {
        let system = try requirePhotoKitSystemLibrary(libraryPath: request.libraryPath)
        guard request.timeoutSeconds > 0, request.timeoutSeconds.isFinite else {
            throw GrannyError(code: "invalid_timeout", message: "Export timeout must be a positive number of seconds.",
                              exitCode: .usageError)
        }
        let directory = try PhotosPathSafety.validatedOutputDirectory(
            request.outputPath,
            homeDirectory: discoveryConfig.homeDirectory,
            systemLibrary: system
        )
        var seen: Set<String> = []
        let wanted = request.ids.map(PhotosLibraryIdentityBridge.assetUUID).filter { seen.insert($0).inserted }
        let records = try libraryEngine.fetchAssets(ids: request.ids)
        let byID = Dictionary(records.map { ($0.id.uppercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let missing = wanted.filter { byID[$0] == nil }
        guard missing.isEmpty else {
            throw GrannyError(
                code: "not_found",
                message: "Media Asset not found in the System Photo Library: \(missing.joined(separator: ", ")).",
                exitCode: .notFound
            )
        }
        let receipts = try await PhotosExportCoordinator(engine: libraryEngine, request: request, directory: directory)
            .run(assets: wanted.compactMap { byID[$0] })
        return PhotosOutput(
            meta: PhotosMeta(
                command: "photos export",
                libraryPath: system.path,
                isSystemLibrary: true,
                total: receipts.count
            ),
            results: receipts
        )
    }
}
