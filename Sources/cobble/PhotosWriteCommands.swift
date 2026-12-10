import ArgumentParser
import SmithCore
import CobblePhotos

extension PhotosCLI {
    struct Import: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "import",
            abstract: "Import Media Assets into the System Photo Library with automatic pairing and duplicate checks."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .write(to: CobblePhotosDomain.descriptor, dryRun: false, rendered) }
        @OptionGroup var selection: LibraryOption
        @Argument(help: "Files or directories to import.") var paths: [String]
        @Option(help: "User Album UUID, path, or title to receive created Media Assets.") var album: String?
        @Flag(help: "Import each passed file individually without Live or RAW+JPEG pairing.") var noPair = false
        @Flag(help: "Import even when a matching Media Asset already exists.") var allowDuplicate = false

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
                libraryPath: selection.path(host)
            ))
            return try photosResponse(output)
        }
    }

    struct Edit: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Update Media Asset metadata in the System Photo Library."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute {
            let write = CommandRoute.write(to: CobblePhotosDomain.descriptor, dryRun: false, rendered)
            return editInput.jsonl == nil ? batchInput.handingOff(write) : editInput.handingOff(write)
        }
        @OptionGroup var selection: LibraryOption
        @OptionGroup var batchInput: PhotosBatchInput
        @OptionGroup var editInput: PhotosBatchEditInput
        @Argument(help: "Media Asset UUIDs or Photos local identifiers.") var ids: [String] = []
        @Flag(inversion: .prefixedNo, help: "Set or clear favorite status.") var favorite: Bool?
        @Flag(inversion: .prefixedNo, help: "Set or clear hidden status.") var hidden: Bool?
        @Option(name: .customLong("date"), help: "Creation timestamp in ISO 8601 format.") var creationDate: String?
        @Option(help: "GPS coordinate as lat,lon.") var location: String?
        @Flag(help: "Clear GPS coordinates.") var clearLocation = false
        @Option(help: "Set caption/description.") var caption: String?
        @Flag(help: "Clear caption/description.") var clearCaption = false
        @Option(help: "Set star rating 0..5, where 0 clears rating.") var rating: Int?
        @Option(name: .customLong("add-keyword"), help: "Add a keyword.") var addKeywords: [String] = []
        @Option(name: .customLong("remove-keyword"), help: "Remove a keyword.")
        var removeKeywords: [String] = []
        @Flag(help: "Clear all keywords.") var clearKeywords = false

        private var hasSharedEdits: Bool {
            [creationDate, location, caption].contains { $0 != nil }
                || favorite != nil || hidden != nil || rating != nil
                || clearLocation || clearCaption || clearKeywords || !addKeywords.isEmpty || !removeKeywords.isEmpty
        }

        func validate() throws {
            guard editInput.isRequested else { return try batchInput.validate(positional: ids) }
            let otherInput = !ids.isEmpty || batchInput.readsStdin || batchInput.idsFrom != nil || hasSharedEdits
            guard !otherInput, editInput.jsonl == nil || editInput.batchJson == nil else {
                throw ValidationError(
                    "--jsonl carries each Media Asset's ID and edits; pass no other IDs, ID input, or edit flags."
                )
            }
        }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            if editInput.isRequested {
                return try renderPage(await PhotosService().editAssetsBatch(
                    editInput.resolve(host: host), libraryPath: selection.path(host)
                ))
            }
            let batch = try batchInput.resolve(positional: ids, host: host)
            let patch = try PhotoEditPatch(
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
                clearKeywords: clearKeywords
            )
            let output = try await PhotosService().editAssets(
                ids: batch.ids, patch: patch, libraryPath: selection.path(host)
            )
            return try renderPage(batch.annotating(output))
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

struct PhotosAlbumCreate: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "create", abstract: "Create a user Album.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .write(to: CobblePhotosDomain.descriptor, dryRun: false, rendered) }
    @OptionGroup var selection: PhotosCLI.LibraryOption
    @Argument(help: "Title of the new user Album.") var title: String

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult {
        try photosResponse(await PhotosService().createAlbum(
            title: title, libraryPath: selection.path(host)
        ))
    }
}

struct PhotosAlbumAdd: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "add", abstract: "Add Media Assets to a user Album.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup fileprivate var membership: PhotosAlbumMembershipInput

    var route: CommandRoute { membership.route(adding: true) }
}

struct PhotosAlbumRemove: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "remove",
        abstract: "Remove Media Asset links from a user Album without deleting them from the library."
    )
    @OptionGroup var options: CobbleOptions
    @OptionGroup fileprivate var membership: PhotosAlbumMembershipInput

    var route: CommandRoute { membership.route(adding: false) }
}

private struct PhotosAlbumMembershipInput: ParsableArguments {
    @OptionGroup var selection: PhotosCLI.LibraryOption
    @OptionGroup var batchInput: PhotosBatchInput
    @Argument(help: "Target user Album UUID, path, or title.") var album: String
    @Argument(help: "Media Asset UUIDs or Photos local identifiers.") var assetIDs: [String] = []

    func validate() throws {
        try batchInput.validate(positional: assetIDs)
    }

    func route(adding: Bool) -> CommandRoute {
        batchInput.handingOff(.write(to: CobblePhotosDomain.descriptor, dryRun: false) { _, _, host in
            let batch = try batchInput.resolve(positional: assetIDs, host: host)
            let service = PhotosService()
            let libraryPath = selection.path(host)
            let output = adding
                ? try await service.addAlbumMembers(album: album, assetIDs: batch.ids, libraryPath: libraryPath)
                : try await service.removeAlbumMembers(album: album, assetIDs: batch.ids, libraryPath: libraryPath)
            return try SmithRenderer.renderList(batch.annotating(output))
        })
    }
}
