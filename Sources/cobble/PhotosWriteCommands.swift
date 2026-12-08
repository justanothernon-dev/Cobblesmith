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
        var route: CommandRoute { .write(to: CobblePhotosDomain.descriptor, dryRun: dryRun, rendered) }
        @OptionGroup var selection: LibraryOption
        @Argument(help: "Files or directories to import.") var paths: [String]
        @Option(help: "User Album UUID, path, or title to receive created Media Assets.") var album: String?
        @Flag(help: "Import each passed file individually without Live or RAW+JPEG pairing.") var noPair = false
        @Flag(help: "Import even when a matching Media Asset already exists.") var allowDuplicate = false
        @Flag(help: "Preview grouping and duplicate matches without writing.") var dryRun = false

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

    struct Edit: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Update Media Asset metadata in the System Photo Library."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute {
            let write = CommandRoute.write(to: CobblePhotosDomain.descriptor, dryRun: dryRun, rendered)
            if requiresLocalValidation { return write.runningLocally(when: true) }
            return editInput.jsonl == nil ? batchInput.handingOff(write) : editInput.handingOff(write)
        }
        @OptionGroup var selection: LibraryOption
        @OptionGroup var batchInput: PhotosBatchInput
        @OptionGroup var editInput: PhotosBatchEditInput
        @Argument(help: "Media Asset UUIDs or Photos local identifiers.") var ids: [String] = []
        @Option(help: "Unsupported in PhotoKit; use --caption instead.") var title: String?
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
        @Flag(help: "Preview before/after metadata changes without writing.") var dryRun = false

        var requiresLocalValidation: Bool { title != nil }

        private var hasSharedEdits: Bool {
            [title, creationDate, location, caption].contains { $0 != nil }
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
                    editInput.resolve(host: host), dryRun: dryRun, libraryPath: selection.path(host)
                ))
            }
            let batch = try batchInput.resolve(positional: ids, host: host)
            let output = try await PhotosService().editAssets(PhotosEditRequest(
                ids: batch.ids,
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
    var route: CommandRoute { .write(to: CobblePhotosDomain.descriptor, dryRun: dryRun, rendered) }
    @OptionGroup var selection: PhotosCLI.LibraryOption
    @Argument(help: "Title of the new user Album.") var title: String
    @Flag(help: "Preview creation without writing.") var dryRun = false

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

struct PhotosAlbumAdd: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "add", abstract: "Add Media Assets to a user Album.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute {
        batchInput.handingOff(.write(to: CobblePhotosDomain.descriptor, dryRun: dryRun, rendered))
    }
    @OptionGroup var selection: PhotosCLI.LibraryOption
    @OptionGroup var batchInput: PhotosBatchInput
    @Argument(help: "Target user Album UUID, path, or title.") var album: String
    @Argument(help: "Media Asset UUIDs or Photos local identifiers.") var assetIDs: [String] = []
    @Flag(help: "Preview membership additions without writing.") var dryRun = false

    func validate() throws {
        try batchInput.validate(positional: assetIDs)
    }

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult {
        let batch = try batchInput.resolve(positional: assetIDs, host: host)
        return try photosResponse(batch.annotating(await PhotosService().addAlbumMembers(
            album: album, assetIDs: batch.ids, dryRun: dryRun, libraryPath: selection.path(host)
        )))
    }
}

struct PhotosAlbumRemove: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "remove",
        abstract: "Remove Media Asset links from a user Album without deleting them from the library."
    )
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute {
        batchInput.handingOff(.write(to: CobblePhotosDomain.descriptor, dryRun: dryRun, rendered))
    }
    @OptionGroup var selection: PhotosCLI.LibraryOption
    @OptionGroup var batchInput: PhotosBatchInput
    @Argument(help: "Target user Album UUID, path, or title.") var album: String
    @Argument(help: "Media Asset UUIDs or Photos local identifiers.") var assetIDs: [String] = []
    @Flag(help: "Preview membership removals without writing.") var dryRun = false

    func validate() throws {
        try batchInput.validate(positional: assetIDs)
    }

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult {
        let batch = try batchInput.resolve(positional: assetIDs, host: host)
        return try photosResponse(batch.annotating(await PhotosService().removeAlbumMembers(
            album: album, assetIDs: batch.ids, dryRun: dryRun, libraryPath: selection.path(host)
        )))
    }
}
