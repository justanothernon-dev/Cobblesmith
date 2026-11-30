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
        let distinct = PhotosLibraryIdentityBridge.preferredAssetIDs(request.ids)
        let wanted = distinct.map(PhotosLibraryIdentityBridge.assetUUID)
        let records = try libraryEngine.fetchAssets(ids: distinct)
        let byID = Dictionary(records.map { ($0.id.uppercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let missing = wanted.filter { byID[$0] == nil }
        guard missing.isEmpty else {
            throw GrannyError(
                code: "not_found",
                message: "Media Asset not found in the System Photo Library: \(missing.joined(separator: ", ")).",
                exitCode: .notFound
            )
        }
        let coordinator = PhotosExportCoordinator(engine: libraryEngine, request: request, directory: directory)
        let (receipts, warnings) = try await coordinator.run(assets: wanted.compactMap { byID[$0] })
        return PhotosOutput(
            meta: PhotosMeta(
                command: "photos export",
                libraryPath: system.path,
                isSystemLibrary: true,
                total: receipts.count, warnings: warnings
            ),
            results: receipts
        )
    }
}
