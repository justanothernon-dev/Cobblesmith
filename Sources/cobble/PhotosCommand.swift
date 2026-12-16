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
        abstract: "Read and manage Media Assets, Persons, and Albums in the System Photo Library as JSON.",
        subcommands: [
            List.self, Get.self, People.self,
            Export.self, PhotosScore.self, Import.self, Update.self, Album.self
        ]
    )

    struct List: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List Media Assets in the System Photo Library."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .host(domain: CobblePhotosDomain.descriptor, rendered) }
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
        @Option(parsing: .unconditional, help: "Minimum original file size in bytes, inclusive.") var minBytes: Int64?
        @Option(parsing: .unconditional, help: "Maximum original file size in bytes, inclusive.") var maxBytes: Int64?
        @Option(help: "Sort descending by date (default) or original file size.") var sort: PhotoQuerySort = .date
        @Option(help: "GPS coordinate center as lat,lon.") var near: String?
        @Option(help: "Radius in kilometers around --near.") var radiusKm: Double?
        @Flag(help: "Include hidden assets.") var includeHidden = false
        @Flag(help: "Include every burst frame.") var includeBurstMembers = false
        @Flag(help: "Attach search-index scene labels, Live Text OCR, keywords, named Persons, Albums, and places.")
        var includeSearchLabels = false
        @Option(help: "Maximum number of results per page (default 25).") var limit: Int?
        @Option(help: "Continue from the previous page's nextCursor.") var cursor: String?

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) throws -> PermissionHostOneShotResult {
            try photosResponse(PhotosService().list(.init(
                from: from, end: end, text: text, album: album,
                person: person, keyword: keyword, label: label, place: place, media: media,
                favorite: favorite, edited: edited, burst: burst, near: near, radiusKm: radiusKm,
                includeHidden: includeHidden, includeBurstMembers: includeBurstMembers,
                limit: limit, cursor: cursor,
                scope: scope, minBytes: minBytes, maxBytes: maxBytes, sort: sort,
                includeSearchLabels: includeSearchLabels
            )))
        }
    }

    struct Get: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Read one Media Asset in full detail by identifier.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .host(domain: CobblePhotosDomain.descriptor, rendered) }
        @Argument(help: "Media Asset UUID or Photos local identifier.") var id: String
        /// Internal flag used by `cobble search` hydration to fetch the compact `list` shape without
        /// decoding faces, search labels, EXIF, shared comments, or burst members.
        @Flag(help: .hidden) var compact = false

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) throws -> PermissionHostOneShotResult {
            if compact {
                return try photosResponse(PhotosService().getSummary(id: id))
            }
            return try photosResponse(PhotosService().get(id: id))
        }
    }
}

extension CobbleCommand {
    func photosResponse<T: Encodable & Sendable>(_ output: PhotosResult<T>) throws -> PermissionHostOneShotResult {
        try renderPage(output)
    }
}
