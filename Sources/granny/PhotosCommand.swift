import ArgumentParser
import GrannyCore
import GrannyPhotos

extension PhotoMediaFilter: ExpressibleByArgument {}

struct PhotosCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "photos", abstract: "Read Photo Libraries, Media Assets, and Albums.",
        subcommands: [Libraries.self, Query.self, Get.self, Albums.self]
    )

    struct LibraryOption: ParsableArguments {
        @Option(help: "Photo Library bundle. Defaults to the System Photo Library.") var library: String?

        func path(_ host: WarmHostInvocation?) -> String? {
            library.map { WarmHostInvocation.resolvePath($0, host: host) }
        }
    }

    struct Libraries: WarmHostCommand {
        static let configuration = CommandConfiguration(abstract: "Discover Photo Library bundles.")
        @OptionGroup var options: GrannyOptions
        @Option(help: "Additional directory to search. Repeat for multiple roots.") var searchRoot: [String] = []

        func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment, host: WarmHostInvocation?)
            throws -> PermissionHostOneShotResult {
            let roots = searchRoot.map { WarmHostInvocation.resolvePath($0, host: host) }
            return try photosResponse(PhotosService().libraries(searchRoots: roots))
        }
    }

    struct Query: WarmHostCommand {
        static let configuration = CommandConfiguration(abstract: "Find Media Assets in a Photo Library.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var selection: LibraryOption
        @Option(help: "Search filenames, titles, captions, and keywords.") var text: String?
        @Option(help: "Match a keyword.") var keyword: String?
        @Option(help: "Album UUID, path, or title.") var album: String?
        @Option(help: "Earliest capture time, as an ISO 8601 timestamp.") var from: String?
        @Option(help: "Exclude captures at or after this ISO 8601 timestamp.") var end: String?
        @Option(help: "Media type or subtype. Repeat to match any selected type.") var media: [PhotoMediaFilter] = []
        @Flag(inversion: .prefixedNo, help: "Filter by favorite status.") var favorite: Bool?
        @Flag(inversion: .prefixedNo, help: "Filter by edit status.") var edited: Bool?
        @Flag(inversion: .prefixedNo, help: "Filter by burst membership.") var burst: Bool?
        @Flag(help: "Include hidden assets.") var includeHidden = false
        @Flag(help: "Include every burst frame.") var includeBurstMembers = false
        @Option(help: "Maximum number of results per page (default 25).") var limit: Int?
        @Option(help: "Continue from the previous page's nextCursor.") var cursor: String?
        @Flag(help: "Return all remaining matches.") var all = false

        func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment, host: WarmHostInvocation?)
            throws -> PermissionHostOneShotResult {
            try photosResponse(PhotosService().query(.init(
                libraryPath: selection.path(host), from: from, end: end, text: text, album: album, keyword: keyword,
                media: media, favorite: favorite, edited: edited, burst: burst, includeHidden: includeHidden,
                includeBurstMembers: includeBurstMembers, limit: limit, cursor: cursor, all: all
            )))
        }
    }

    struct Get: WarmHostCommand {
        static let configuration = CommandConfiguration(abstract: "Read one Media Asset by identifier.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var selection: LibraryOption
        @Argument(help: "Media Asset UUID or Photos local identifier.") var id: String

        func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment, host: WarmHostInvocation?)
            throws -> PermissionHostOneShotResult {
            try photosResponse(PhotosService().get(id: id, libraryPath: selection.path(host)))
        }
    }

    struct Albums: WarmHostCommand {
        static let configuration = CommandConfiguration(abstract: "List user Albums with paths and asset counts.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var selection: LibraryOption
        @Flag(help: "Count hidden assets.") var includeHidden = false

        func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment, host: WarmHostInvocation?)
            throws -> PermissionHostOneShotResult {
            try photosResponse(PhotosService().albums(libraryPath: selection.path(host), includeHidden: includeHidden))
        }
    }
}

private extension WarmHostCommand {
    func photosResponse<T>(_ output: PhotosOutput<T>) throws -> PermissionHostOneShotResult {
        try render(meta: output.meta, results: output.results, exitCode: output.exitCode,
                   preservingFalseFor: ["isSystemLibrary", "isBurstPick", "exists"],
                   preservingEmptyArraysFor: ["results"])
    }
}
