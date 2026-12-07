import Foundation
import SmithCore

/// Request options for `cobble photos people --export-crops`.
public struct PhotosPeopleCropExportRequest: Sendable, Equatable {
    public let libraryPath: String?
    public let includeHidden: Bool
    public let includeUnnamed: Bool
    public let unnamedOnly: Bool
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
        unnamedOnly: Bool = false,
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
        self.unnamedOnly = unnamedOnly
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

    public func validate() throws {
        guard (64...1024).contains(cropSize) else {
            throw invalidQuery("--crop-size must be between 64 and 1024.")
        }
        try requireOneUnnamedMode(includeUnnamed: includeUnnamed, unnamedOnly: unnamedOnly)
        try requireAtLeastOne([("--samples", samples), ("--min-faces", minFaces), ("--limit", limit)])
        try requireValidExportTimeout(timeoutSeconds)
    }
}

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

    public func exportPeopleCrops(
        _ request: PhotosPeopleCropExportRequest
    ) async throws -> PhotosResult<PhotoPersonInfo> {
        try request.validate()
        let system = try requirePhotoKitSystemLibrary(libraryPath: request.libraryPath)
        let directory = try Self.outputDirectory(
            request.outputPath, homeDirectory: discoveryConfig.homeDirectory, systemLibrary: system
        )
        let clusters = try PhotosSQLiteStore.read(library: system) { store in
            guard try PhotosSchemaResolver(store).hasPeople else { return [PhotosFaceCropExporter.Cluster]() }
            return try PhotosPeopleAndFacesDecoder(store: store).cropClusters(request)
        }
        let (people, warnings) = try await PhotosFaceCropExporter(engine: libraryEngine, request: request)
            .run(clusters, in: directory)
        return SmithPage(outcome: SmithOutcome(warnings: warnings, total: people.count),
                         extras: PhotosOutcomeExtras(), results: people)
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
