import ArgumentParser
import SmithCore
import CobblePhotos

extension PhotosCLI {
    struct Export: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Export Media Assets from the System Photo Library."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .host(domain: CobblePhotosDomain.descriptor, rendered) }
        @OptionGroup var selection: LibraryOption
        @Argument(help: "Media Asset UUIDs or Photos local identifiers.") var ids: [String]
        @Option(name: .customLong("out"), help: "Destination directory path.") var outputPath: String
        @Option(help: "Export rendition variant (current, original, preview).")
        var variant: PhotoExportVariant = .current
        @Flag(help: "Allow downloading evicted media from iCloud.") var download = false
        @Option(help: "Per-item iCloud download timeout in seconds.") var timeout: Double = 60.0
        @Flag(help: "Overwrite existing destination files.") var overwrite = false
        @Option(help: "Maximum preview pixel dimension on the longest edge (preview variant only).")
        var maxSize: Int?

        func validate() throws {
            guard let maxSize else { return }
            guard maxSize > 0 else { throw ValidationError("--max-size must be a positive number of pixels.") }
            guard variant == .preview else { throw ValidationError("--max-size needs --variant preview.") }
        }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let resolvedOut = WarmHostInvocation.resolvePath(outputPath, host: host)
            let output = try await PhotosService().export(PhotosExportRequest(
                ids: ids,
                outputPath: resolvedOut,
                variant: variant,
                download: download,
                timeoutSeconds: timeout,
                overwrite: overwrite,
                libraryPath: selection.path(host),
                maxDimension: maxSize
            ))
            return try photosResponse(output)
        }
    }
}
