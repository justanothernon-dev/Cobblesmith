import ArgumentParser
import Foundation
import GrannyCore
import GrannyPhotos

extension PhotosCLI {
    struct Import: WarmHostCommand {
        static let configuration = CommandConfiguration(
            commandName: "import",
            abstract: "Import Media Assets into the System Photo Library with automatic pairing and duplicate checks."
        )
        @OptionGroup var options: GrannyOptions
        @OptionGroup var selection: LibraryOption
        @Argument(help: "Files or directories to import.") var paths: [String]
        @Option(help: "User Album UUID, path, or title to receive created Media Assets.") var album: String?
        @Flag(help: "Import each passed file individually without Live or RAW+JPEG pairing.") var noPair = false
        @Flag(help: "Import even when a matching Media Asset already exists.") var allowDuplicate = false
        @Flag(help: "Preview grouping and duplicate matches without writing.") var dryRun = false

        var executionLane: PermissionHostWireRequest.Lane { dryRun ? .concurrent : .serializedWrite }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let resolvedPaths = paths.map { WarmHostInvocation.resolvePath($0, host: host) }
            let output = try await PhotosService().importAssets(PhotosImportRequest(
                paths: resolvedPaths,
                album: album,
                noPair: noPair,
                allowDuplicate: allowDuplicate,
                dryRun: dryRun,
                libraryPath: selection.path(host)
            ))
            return try photosResponse(output)
        }
    }

    struct Edit: WarmHostCommand {
        static let configuration = CommandConfiguration(
            abstract: "Update Media Asset metadata in the System Photo Library."
        )
        @OptionGroup var options: GrannyOptions
        @OptionGroup var selection: LibraryOption
        @Argument(help: "Media Asset UUIDs or Photos local identifiers.") var ids: [String]
        @Option(help: "Unsupported in PhotoKit; use --caption instead.") var title: String?
        @Flag(inversion: .prefixedNo, help: "Set or clear favorite status.") var favorite: Bool?
        @Flag(inversion: .prefixedNo, help: "Set or clear hidden status.") var hidden: Bool?
        @Option(name: .customLong("date"), help: "Creation timestamp in ISO 8601 format.") var creationDate: String?
        @Option(help: "GPS coordinate as lat,lon.") var location: String?
        @Flag(help: "Clear GPS coordinates.") var clearLocation = false
        @Option(help: "Set caption/description (macOS 27+).") var caption: String?
        @Flag(help: "Clear caption/description (macOS 27+).") var clearCaption = false
        @Option(help: "Set star rating 0..5, where 0 clears rating (macOS 27+).") var rating: Int?
        @Option(name: .customLong("add-keyword"), help: "Add a keyword (macOS 27+).") var addKeywords: [String] = []
        @Option(name: .customLong("remove-keyword"), help: "Remove a keyword (macOS 27+).")
        var removeKeywords: [String] = []
        @Flag(help: "Clear all keywords (macOS 27+).") var clearKeywords = false
        @Flag(help: "Preview before/after metadata changes without writing.") var dryRun = false

        var executionLane: PermissionHostWireRequest.Lane { dryRun ? .concurrent : .serializedWrite }

        /// In-process 0 ms validation for `--title` and macOS 27+ flags runs before spawning the Permission Host!
        var permissionRequirement: CommandPermissionRequirement {
            let uses27Flag = caption != nil || clearCaption || rating != nil
                || !addKeywords.isEmpty || !removeKeywords.isEmpty || clearKeywords
            if title != nil { return .zeroPermission }
            if uses27Flag, !LivePhotosLibraryEngine().supportsMacOS27ExtendedEdits(
                operatingSystemVersion: ProcessInfo.processInfo.operatingSystemVersion
            ) {
                return .zeroPermission
            }
            return Self.permissionRequirement
        }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let output = try await PhotosService().editAssets(PhotosEditRequest(
                ids: ids,
                title: title,
                favorite: favorite,
                hidden: hidden,
                creationDate: creationDate,
                location: location,
                clearLocation: clearLocation,
                caption: caption,
                clearCaption: clearCaption,
                rating: rating,
                addKeywords: addKeywords,
                removeKeywords: removeKeywords,
                clearKeywords: clearKeywords,
                dryRun: dryRun,
                libraryPath: selection.path(host)
            ))
            return try render(
                meta: output.meta, results: output.results, exitCode: output.exitCode,
                preservingFalseFor: ["isSystemLibrary", "dryRun", "isFavorite", "isHidden"],
                preservingEmptyArraysFor: ["results", "changedFields", "keywords"]
            )
        }
    }

    struct Album: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "album",
            abstract: "Create user Albums or add and remove Media Asset memberships.",
            subcommands: [PhotosAlbumCreate.self, PhotosAlbumAdd.self, PhotosAlbumRemove.self]
        )
    }
}

struct PhotosAlbumCreate: WarmHostCommand {
    static let configuration = CommandConfiguration(commandName: "create", abstract: "Create a user Album.")
    @OptionGroup var options: GrannyOptions
    @OptionGroup var selection: PhotosCLI.LibraryOption
    @Argument(help: "Title of the new user Album.") var title: String
    @Flag(help: "Preview creation without writing.") var dryRun = false

    var executionLane: PermissionHostWireRequest.Lane { dryRun ? .concurrent : .serializedWrite }

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult {
        try photosResponse(await PhotosService().createAlbum(
            title: title, dryRun: dryRun, libraryPath: selection.path(host)
        ))
    }
}

struct PhotosAlbumAdd: WarmHostCommand {
    static let configuration = CommandConfiguration(commandName: "add", abstract: "Add Media Assets to a user Album.")
    @OptionGroup var options: GrannyOptions
    @OptionGroup var selection: PhotosCLI.LibraryOption
    @Argument(help: "Target user Album UUID, path, or title.") var album: String
    @Argument(help: "Media Asset UUIDs or Photos local identifiers.") var assetIDs: [String]
    @Flag(help: "Preview membership additions without writing.") var dryRun = false

    var executionLane: PermissionHostWireRequest.Lane { dryRun ? .concurrent : .serializedWrite }

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult {
        try photosResponse(await PhotosService().addAlbumMembers(
            album: album, assetIDs: assetIDs, dryRun: dryRun, libraryPath: selection.path(host)
        ))
    }
}

struct PhotosAlbumRemove: WarmHostCommand {
    static let configuration = CommandConfiguration(
        commandName: "remove",
        abstract: "Remove Media Asset links from a user Album without deleting them from the library."
    )
    @OptionGroup var options: GrannyOptions
    @OptionGroup var selection: PhotosCLI.LibraryOption
    @Argument(help: "Target user Album UUID, path, or title.") var album: String
    @Argument(help: "Media Asset UUIDs or Photos local identifiers.") var assetIDs: [String]
    @Flag(help: "Preview membership removals without writing.") var dryRun = false

    var executionLane: PermissionHostWireRequest.Lane { dryRun ? .concurrent : .serializedWrite }

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult {
        try photosResponse(await PhotosService().removeAlbumMembers(
            album: album, assetIDs: assetIDs, dryRun: dryRun, libraryPath: selection.path(host)
        ))
    }
}
