import Foundation
import SmithCore

private func requireValidExportTimeout(_ seconds: Double) throws {
    guard seconds > 0, seconds.isFinite else {
        throw SmithError(code: "invalid_timeout", message: "Export timeout must be a positive number of seconds.",
                          exitCode: .usageError)
    }
}

extension PhotosService {
    static func outputDirectory(_ path: String, homeDirectory: URL, systemLibrary: URL) throws -> URL {
        let policy = SmithPathSafetyErrorPolicy(
            invalidPath: SmithPathSafetyErrorPolicy.standard.invalidPath,
            protectedPath: {
                SmithError(code: "protected_output_path", message: $0, exitCode: .permissionOrGuardBlocked,
                           remediation: "Choose a destination outside Apple app containers and Photo Library bundles.")
            }
        )
        let context = SmithPathValidationContext(homeDirectories: SmithPathSafety.liveHomes() + [homeDirectory],
                                                 additionalProtectedRoots: [systemLibrary], policy: policy)
        return try SmithPathSafety.validatedOutputDirectory(path, context: context)
    }

    public func export(_ request: PhotosExportRequest) async throws -> PhotosResult<PhotoExportReceipt> {
        let system = try requirePhotoKitSystemLibrary(libraryPath: request.libraryPath)
        try requireValidExportTimeout(request.timeoutSeconds)
        let directory = try Self.outputDirectory(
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
            throw SmithError(
                code: "not_found",
                message: "Media Asset not found in the System Photo Library: \(missing.joined(separator: ", ")).",
                exitCode: .notFound
            )
        }
        let coordinator = PhotosExportCoordinator(engine: libraryEngine, request: request, directory: directory)
        let (receipts, warnings) = try await coordinator.run(assets: wanted.compactMap { byID[$0] })
        return SmithPage(outcome: SmithOutcome(warnings: warnings, total: receipts.count),
                         extras: PhotosOutcomeExtras(), results: receipts)
    }
}
