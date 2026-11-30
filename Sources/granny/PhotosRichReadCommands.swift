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
        @Option(parsing: .unconditional, help: "Minimum number of visible, non-trashed Media Assets.")
        var minFaces: Int?
        @Option(help: "Filter by detection kind (repeatable).") var detectionKind: [PhotoPersonDetectionKind] = []
        @Option(parsing: .unconditional, help: "Maximum number of results.") var limit: Int?
        @Option(parsing: .unconditional, help: "Maximum representative Media Assets per Person or Face Cluster.")
        var samples: Int?
        @Option(help: "Export deduplicated face crops to this directory.") var exportCrops: String?
        @Option(parsing: .unconditional, help: "Face crop width and height in pixels (64–1024).") var cropSize = 256
        @Flag(help: "Export a context preview beside each crop.") var includeContext = false
        @Flag(help: "Allow downloading previews from iCloud.") var download = false
        @Option(parsing: .unconditional, help: "Per-preview timeout in seconds.") var timeout = 60.0
        @Flag(help: "Overwrite existing crop and context files.") var overwrite = false

        var requiresLocalValidation: Bool {
            guard let request = cropRequest(host: nil) else { return false }
            return (try? request.validate()) == nil
        }

        private func cropRequest(host: WarmHostInvocation?) -> PhotosPeopleCropExportRequest? {
            guard let exportCrops else { return nil }
            let outputPath = exportCrops.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? exportCrops : WarmHostInvocation.resolvePath(exportCrops, host: host)
            return PhotosPeopleCropExportRequest(
                libraryPath: selection.path(host), includeHidden: includeHidden, includeUnnamed: includeUnnamed,
                minFaces: minFaces, detectionKinds: detectionKind, limit: limit, samples: samples ?? 3,
                outputPath: outputPath, cropSize: cropSize, includeContext: includeContext,
                download: download, timeoutSeconds: timeout, overwrite: overwrite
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
                output = try service.people(
                    libraryPath: selection.path(host), includeHidden: includeHidden, includeUnnamed: includeUnnamed,
                    minFaces: minFaces, detectionKinds: detectionKind, limit: limit, samples: samples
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
