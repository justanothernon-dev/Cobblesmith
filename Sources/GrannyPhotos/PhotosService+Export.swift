import Foundation
import GrannyCore

/// Request options for `granny photos people --export-crops`.
public struct PhotosPeopleCropExportRequest: Sendable, Equatable {
    public let libraryPath: String?
    public let includeHidden: Bool
    public let includeUnnamed: Bool
    public let minFaces: Int?
    public let detectionKinds: [PhotoPersonDetectionKind]
    public let limit: Int?
    public let samples: Int
    public let outputPath: String
    public let cropSize: Int
    public let includeContext: Bool
    public let download: Bool
    public let timeoutSeconds: Double
    public let overwrite: Bool

    public init(
        libraryPath: String? = nil,
        includeHidden: Bool = false,
        includeUnnamed: Bool = false,
        minFaces: Int? = nil,
        detectionKinds: [PhotoPersonDetectionKind] = [],
        limit: Int? = nil,
        samples: Int = 3,
        outputPath: String,
        cropSize: Int = 256,
        includeContext: Bool = false,
        download: Bool = false,
        timeoutSeconds: Double = 60.0,
        overwrite: Bool = false
    ) {
        self.libraryPath = libraryPath
        self.includeHidden = includeHidden
        self.includeUnnamed = includeUnnamed
        self.minFaces = minFaces
        self.detectionKinds = detectionKinds
        self.limit = limit
        self.samples = samples
        self.outputPath = outputPath
        self.cropSize = cropSize
        self.includeContext = includeContext
        self.download = download
        self.timeoutSeconds = timeoutSeconds
        self.overwrite = overwrite
    }
}

extension PhotosService {
    public func exportPeopleCrops(
        _ request: PhotosPeopleCropExportRequest
    ) async throws -> PhotosOutput<PhotoPersonInfo> {
        _ = request
        throw GrannyError(code: "not_implemented", message: "Face crop export is not implemented yet.")
    }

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
