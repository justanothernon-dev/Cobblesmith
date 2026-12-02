import ArgumentParser
import Foundation
import GrannyCore
import GrannyPhotos

extension PhotoPersonDetectionKind: ExpressibleByArgument {
    public static var allValueStrings: [String] { allCases.filter { $0 != .unknown }.map(\.rawValue) }

    public init?(argument: String) {
        guard Self.allValueStrings.contains(argument) else { return nil }
        self.init(rawValue: argument)
    }
}

extension PhotosCLI {
    struct People: PhotosHostCommand {
        static let configuration = CommandConfiguration(
            abstract: "List named Persons and optionally unnamed Face Clusters. Export face crops on request."
        )
        @OptionGroup var options: GrannyOptions
        @OptionGroup var selection: LibraryOption
        @Flag(help: "Count hidden assets.") var includeHidden = false
        @Flag(help: "Include unnamed Face Clusters and sort by asset count.") var includeUnnamed = false
        @Flag(help: "List only unnamed Face Clusters, sorted by asset count.") var unnamedOnly = false
        @Option(parsing: .unconditional, help: "Minimum number of visible, non-trashed Media Assets.")
        var minFaces: Int?
        @Option(help: "Filter by detection kind (repeatable).") var detectionKind: [PhotoPersonDetectionKind] = []
        @Option(parsing: .unconditional, help: "Maximum number of results.") var limit: Int?
        @Option(parsing: .unconditional, help: "Maximum representative Media Assets per Person or Face Cluster.")
        var samples: Int?
        @Option(help: "Export deduplicated face crops to this directory.") var exportCrops: String?
        @Option(parsing: .unconditional, help: "Face crop width and height in pixels (64–1024, default 256).")
        var cropSize: Int?
        @Flag(help: "Export a context preview beside each crop.") var includeContext = false
        @Flag(help: "Allow downloading previews from iCloud.") var download = false
        @Option(parsing: .unconditional, help: "Per-preview timeout in seconds (default 60).")
        var timeout: Double?
        @Flag(help: "Overwrite existing crop and context files.") var overwrite = false

        private var hasCropOnlyFlags: Bool {
            cropSize != nil || includeContext || download || timeout != nil || overwrite
        }

        var requiresLocalValidation: Bool {
            if includeUnnamed, unnamedOnly { return true }
            if exportCrops == nil { return hasCropOnlyFlags }
            guard let request = cropRequest(host: nil) else { return false }
            return (try? request.validate()) == nil
        }

        private func cropRequest(host: WarmHostInvocation?) -> PhotosPeopleCropExportRequest? {
            guard let exportCrops else { return nil }
            let outputPath = exportCrops.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? exportCrops : WarmHostInvocation.resolvePath(exportCrops, host: host)
            return PhotosPeopleCropExportRequest(
                libraryPath: selection.path(host), includeHidden: includeHidden, includeUnnamed: includeUnnamed,
                unnamedOnly: unnamedOnly, minFaces: minFaces, detectionKinds: detectionKind, limit: limit,
                samples: samples ?? 3,
                outputPath: outputPath, cropSize: cropSize ?? 256, includeContext: includeContext,
                download: download, timeoutSeconds: timeout ?? 60.0, overwrite: overwrite
            )
        }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let service = PhotosService()
            let output: PhotosOutput<PhotoPersonInfo>
            if let request = cropRequest(host: host) {
                output = try await service.exportPeopleCrops(request)
            } else {
                if hasCropOnlyFlags {
                    throw GrannyError(
                        code: "invalid_query",
                        message: "Crop export options require --export-crops <dir>.",
                        exitCode: .usageError
                    )
                }
                output = try service.people(
                    libraryPath: selection.path(host), includeHidden: includeHidden, includeUnnamed: includeUnnamed,
                    unnamedOnly: unnamedOnly, minFaces: minFaces, detectionKinds: detectionKind, limit: limit,
                    samples: samples
                )
            }
            return try render(
                meta: output.meta,
                results: output.results,
                exitCode: output.exitCode,
                preservingFalseFor: ["isSystemLibrary", "isFavorite", "isNamed", "degraded", "downloadedFromCloud"],
                preservingEmptyArraysFor: ["results", "sampleAssetIds", "exportedCrops"]
            )
        }
    }
}
