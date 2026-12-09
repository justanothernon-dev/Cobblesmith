import ArgumentParser
import SmithCore
import CobblePhotos

extension PhotosCLI {
    struct Duplicates: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Audit duplicate Media Assets in a Photo Library.")

        static let defaultView: OutputView = .summary

        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        var route: CommandRoute {
            .host(domain: CobblePhotosDomain.descriptor, rendered).runningLocally(when: requiresLocalValidation)
        }
        @OptionGroup var selection: LibraryOption
        @Option(help: "Asset scope (personal by default, shared_album, or syndicated).")
        var scope: PhotoAssetScope = .personal
        @Option(parsing: .unconditional, help: "Minimum original file size in bytes, inclusive.") var minBytes: Int64?
        @Flag(help: "Include hidden Media Assets.") var includeHidden = false
        @Flag(help: "Confirm matches with SHA-256 of locally available originals.") var verifyHash = false
        @Flag(help: "Include Apple Photos perceptual duplicate groups.") var includePerceptual = false
        @Option(parsing: .unconditional, help: "Maximum number of groups (default 25).") var limit: Int?
        @Flag(help: "Return all matching groups.") var all = false

        var requiresLocalValidation: Bool { request(host: nil).hasInvalidBounds }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) throws -> PermissionHostOneShotResult {
            try photosResponse(PhotosService().duplicates(request(host: host)))
        }

        private func request(host: WarmHostInvocation?) -> PhotosDuplicatesRequest {
            PhotosDuplicatesRequest(
                libraryPath: selection.path(host), scope: scope, minBytes: minBytes, includeHidden: includeHidden,
                verifyHash: verifyHash, includePerceptual: includePerceptual, limit: limit, all: all,
                view: viewOptions.view ?? Self.defaultView
            )
        }
    }
}
