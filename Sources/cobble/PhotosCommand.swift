import ArgumentParser
import SmithCore
import CobblePhotos

extension PhotoMediaFilter: ExpressibleByArgument {}
extension PhotoExportVariant: ExpressibleByArgument {}
extension PhotoAssetScope: ExpressibleByArgument {}
extension PhotoQuerySort: ExpressibleByArgument {}

struct PhotosCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "photos",
        abstract: "Read and manage Apple Photos Libraries, Media Assets, Persons, and Albums as JSON.",
        subcommands: [
            Libraries.self, Query.self, Get.self, Albums.self, People.self, Duplicates.self,
            Export.self, PhotosScore.self, Import.self, Edit.self, Album.self
        ]
    )

    struct LibraryOption: ParsableArguments {
        @Option(help: "Photo Library bundle. Defaults to the System Photo Library.") var library: String?

        func path(_ host: WarmHostInvocation?) -> String? {
            library.map { WarmHostInvocation.resolvePath($0, host: host) }
        }
    }

    struct Libraries: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Discover Photo Library bundles.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .host(domain: CobblePhotosDomain.descriptor, rendered) }
        @OptionGroup var selection: LibraryOption
        @Option(help: "Additional directory to search. Repeat for multiple roots.") var searchRoot: [String] = []

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) throws -> PermissionHostOneShotResult {
            let roots = searchRoot.map { WarmHostInvocation.resolvePath($0, host: host) }
            return try photosResponse(PhotosService().libraries(searchRoots: roots, libraryPath: selection.path(host)))
        }
    }

    struct Query: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Find Media Assets in a Photo Library.")
        static let defaultView: OutputView = .summary
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        var route: CommandRoute { .host(domain: CobblePhotosDomain.descriptor, rendered) }
        @OptionGroup var selection: LibraryOption
        @Option(help: "Search filenames, titles, captions, keywords, and places.") var text: String?
        @Option(help: "Match a keyword.") var keyword: String?
        @Option(help: "Album UUID, path, or title.") var album: String?
        @Option(help: "Named Person display name or Face Cluster UUID.") var person: String?
        @Option(help: "Search-index scene or landmark label.") var label: String?
        @Option(help: "Saved reverse-geocoded place substring.") var place: String?
        @Option(help: "Earliest capture time, as an ISO 8601 timestamp.") var from: String?
        @Option(name: .customLong("to"), help: "Exclude captures at or after this ISO 8601 timestamp.")
        var end: String?
        @Option(help: "Media type or subtype. Repeat to match any selected type.") var media: [PhotoMediaFilter] = []
        @Flag(inversion: .prefixedNo, help: "Filter by favorite status.") var favorite: Bool?
        @Flag(inversion: .prefixedNo, help: "Filter by edit status.") var edited: Bool?
        @Flag(inversion: .prefixedNo, help: "Filter by burst membership.") var burst: Bool?
        @Option(help: "Asset scope (personal, shared_album, or syndicated).") var scope: PhotoAssetScope?
        @Flag(inversion: .prefixedNo, help: "Match shared albums and syndicated assets, or only personal assets.")
        var shared: Bool?
        @Option(parsing: .unconditional, help: "Minimum original file size in bytes, inclusive.") var minBytes: Int64?
        @Option(parsing: .unconditional, help: "Maximum original file size in bytes, inclusive.") var maxBytes: Int64?
        @Option(help: "Sort descending by date (default) or original file size.") var sort: PhotoQuerySort = .date
        @Option(help: "GPS coordinate center as lat,lon.") var near: String?
        @Option(help: "Radius in kilometers around --near.") var radiusKm: Double?
        @Flag(help: "Include hidden assets.") var includeHidden = false
        @Flag(help: "Include every burst frame.") var includeBurstMembers = false
        @Flag(help: "Attach search-index scene labels, Live Text OCR, named Persons, Albums, and places.")
        var includeSearchLabels = false
        @Option(help: "Maximum number of results per page (default 25).") var limit: Int?
        @Option(help: "Continue from the previous page's nextCursor.") var cursor: String?
        @Flag(help: "Return all remaining matches.") var all = false

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) throws -> PermissionHostOneShotResult {
            try photosResponse(PhotosService().query(.init(
                libraryPath: selection.path(host), from: from, end: end, text: text, album: album,
                person: person, keyword: keyword, label: label, place: place, media: media,
                favorite: favorite, edited: edited, burst: burst, near: near, radiusKm: radiusKm,
                includeHidden: includeHidden, includeBurstMembers: includeBurstMembers,
                limit: limit, cursor: cursor, all: all,
                scope: scope, shared: shared, minBytes: minBytes, maxBytes: maxBytes, sort: sort,
                includeSearchLabels: includeSearchLabels,
                view: viewOptions.view ?? Self.defaultView
            )))
        }
    }

    struct Get: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Read one Media Asset by identifier.")
        static let defaultView: OutputView = .full
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        var route: CommandRoute { .host(domain: CobblePhotosDomain.descriptor, rendered) }
        @OptionGroup var selection: LibraryOption
        @Argument(help: "Media Asset UUID or Photos local identifier.") var id: String

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) throws -> PermissionHostOneShotResult {
            try photosResponse(PhotosService().get(
                id: id, libraryPath: selection.path(host), view: viewOptions.view ?? Self.defaultView
            ))
        }
    }

    struct Albums: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "List user Albums and iCloud Shared Albums with paths and asset counts."
        )
        static let defaultView: OutputView = .summary
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        var route: CommandRoute { .host(domain: CobblePhotosDomain.descriptor, rendered) }
        @OptionGroup var selection: LibraryOption
        @Flag(help: "Count hidden assets.") var includeHidden = false

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) throws -> PermissionHostOneShotResult {
            try photosResponse(PhotosService().albums(
                libraryPath: selection.path(host), includeHidden: includeHidden,
                view: viewOptions.view ?? Self.defaultView
            ))
        }
    }
}

extension CobbleCommand {
    func photosResponse<T: Encodable & Sendable>(_ output: PhotosResult<T>) throws -> PermissionHostOneShotResult {
        try renderPage(output)
    }
}
