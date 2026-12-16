import Foundation
import SmithCore

/// A rendered-ready Photos page with shared run outcome and no domain-specific line-1 extras.
public typealias PhotosResult<Item: Encodable & Sendable> = SmithPage<EmptyOutcomeExtras, Item>

/// Media type and subtype filters accepted by `cobble photos list --media`.
public enum PhotoMediaFilter: String, Codable, Sendable, Equatable, CaseIterable {
    case image
    case video
    case live
    case raw
    case screenshot
    case selfie
    case panorama
    case slomo
    case timelapse
    case screenRecording = "screen-recording"
    case spatial
}

/// Geographic coordinate on a Media Asset.
public struct PhotoCoordinate: Codable, Sendable, Equatable {
    public let latitude: Double
    public let longitude: Double
}

extension PhotoCoordinate {
    static func parse(_ text: String) -> Self? {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, let lat = Double(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)),
              let lon = Double(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return validated(latitude: lat, longitude: lon)
    }

    static func validated(latitude: Double, longitude: Double) -> Self? {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        return Self(latitude: latitude, longitude: longitude)
    }
}

/// Classification of an Album in a Photo Library.
public enum PhotoAlbumKind: String, Codable, Sendable, Equatable {
    case user
    case shared
}

/// Summary of a user Album or iCloud Shared Album returned by `cobble photos album list`.
public struct PhotoAlbumInfo: Encodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let kind: PhotoAlbumKind
    public let folderPath: String?
    public let path: String
    public let assetCount: Int
    public let startDate: Date?
    public let endDate: Date?
    public let owner: String?
    public let participants: [PhotoShareParticipant]

    private enum CodingKeys: String, CodingKey {
        case id, title, kind, folderPath, path, assetCount, startDate, endDate, owner, participants
    }

    init(
        id: String,
        title: String,
        kind: PhotoAlbumKind = .user,
        folderPath: String? = nil,
        path: String? = nil,
        assetCount: Int,
        startDate: Date? = nil,
        endDate: Date? = nil,
        owner: String? = nil,
        participants: [PhotoShareParticipant] = []
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.folderPath = folderPath
        if let path {
            self.path = path
        } else if let folderPath, !folderPath.isEmpty {
            self.path = "\(folderPath)/\(title)"
        } else {
            self.path = title
        }
        self.assetCount = assetCount
        self.startDate = startDate
        self.endDate = endDate
        self.owner = owner
        self.participants = participants
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(title, forKey: .title)
        try fields.encode(kind, forKey: .kind)
        try fields.encodeIfPresent(nonEmpty(folderPath), forKey: .folderPath)
        try fields.encode(path, forKey: .path)
        try fields.encode(assetCount, forKey: .assetCount)
        try fields.encodeIfPresent(startDate, forKey: .startDate)
        try fields.encodeIfPresent(endDate, forKey: .endDate)
        try fields.encodeIfPresent(owner, forKey: .owner)
        if !participants.isEmpty { try fields.encode(participants, forKey: .participants) }
    }
}

/// Where a Media Asset came from in the Photo Library.
public enum PhotoAssetScope: String, Codable, Sendable, Equatable {
    case personal
    case sharedAlbum = "shared_album"
    case syndicated
}

/// Ordering of Media Assets returned by `cobble photos list`.
public enum PhotoQuerySort: String, Codable, Sendable, Equatable {
    case date
    case size
}

/// Compact Media Asset summary returned by `cobble photos list`.
public struct PhotoAssetSummary: Encodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let originalFilename: String?
    public let mediaKind: String
    public let uti: String?
    public let subtypes: [String]
    public let creationDate: Date?
    public let durationSeconds: Double?
    public let title: String?
    public let caption: String?
    public let keywords: [String]
    public let rating: Int?
    public let isFavorite: Bool
    public let isHidden: Bool
    public let isEdited: Bool
    public let adjustmentTimestamp: Date?
    public let isBurst: Bool
    public let burstCount: Int?
    public let location: PhotoCoordinate?
    public let scope: PhotoAssetScope
    public let sizeBytes: Int64?
    public var albums: [String] = []
    public var persons: [String] = []
    public var place: PhotoPlaceInfo?
    public var searchLabels: PhotoSearchLabels?

    enum CodingKeys: String, CodingKey {
        case id, originalFilename, mediaKind, subtypes, creationDate, durationSeconds
        case title, caption, keywords, isFavorite, isHidden, isEdited, adjustmentTimestamp, isBurst
        case scope, sizeBytes, albums, persons, place, searchLabels
    }
}

extension PhotoAssetSummary {
    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encodeIfPresent(nonEmpty(originalFilename), forKey: .originalFilename)
        try fields.encode(mediaKind, forKey: .mediaKind)
        if !subtypes.isEmpty { try fields.encode(subtypes, forKey: .subtypes) }
        try fields.encodeIfPresent(creationDate, forKey: .creationDate)
        try fields.encodeIfPresent(durationSeconds, forKey: .durationSeconds)
        try fields.encodeIfPresent(nonEmpty(title), forKey: .title)
        try fields.encodeIfPresent(nonEmpty(caption), forKey: .caption)
        if isFavorite { try fields.encode(true, forKey: .isFavorite) }
        if isHidden { try fields.encode(true, forKey: .isHidden) }
        if isEdited { try fields.encode(true, forKey: .isEdited) }
        try fields.encodeIfPresent(adjustmentTimestamp, forKey: .adjustmentTimestamp)
        if isBurst { try fields.encode(true, forKey: .isBurst) }
        if scope != .personal { try fields.encode(scope, forKey: .scope) }
        try fields.encodeIfPresent(sizeBytes, forKey: .sizeBytes)
        try encodeEnrichment(to: &fields)
    }

    private func encodeEnrichment(to fields: inout KeyedEncodingContainer<CodingKeys>) throws {
        if !keywords.isEmpty { try fields.encode(keywords, forKey: .keywords) }
        if !albums.isEmpty { try fields.encode(albums, forKey: .albums) }
        if !persons.isEmpty { try fields.encode(persons, forKey: .persons) }
        try fields.encodeIfPresent(place, forKey: .place)
        if let searchLabels, !searchLabels.isEmpty { try fields.encode(searchLabels, forKey: .searchLabels) }
    }

    init(row: PhotoSQLRow) throws {
        guard let uuid = row.string("ZUUID"),
              row.string("ZFILENAME") != nil,
              let scope = row.string("assetScope").flatMap(PhotoAssetScope.init(rawValue:)) else {
            throw PhotosSchemaResolver.unsupported("Could not decode Media Asset metadata.")
        }
        let keywords: [String]
        if let json = row.string("keywords") {
            guard let decoded = try? JSONDecoder().decode([String].self, from: Data(json.utf8)) else {
                throw PhotosSchemaResolver.unsupported("Could not decode Media Asset metadata.")
            }
            keywords = decoded
        } else {
            keywords = []
        }
        let mediaKind = switch row.integer("ZKIND") {
        case 0: "image"
        case 1: "video"
        default: "unknown"
        }
        let uti = CompactUTITable.identifier(row.string("uti"))
        let rating = row.integer("rating").flatMap { $0 != 0 ? $0 : nil }
        self.init(
            id: uuid.uppercased(),
            originalFilename: nonEmpty(row.string("ZORIGINALFILENAME")),
            mediaKind: mediaKind,
            uti: uti,
            subtypes: PhotosModelConstants.subtypes(row, uti: uti),
            creationDate: row.date("ZDATECREATED"),
            durationSeconds: mediaKind == "image" ? nil : roundedOneDecimalPositive(row.number("ZDURATION")),
            title: row.string("ZTITLE"),
            caption: row.string("ZLONGDESCRIPTION"),
            keywords: keywords,
            rating: rating,
            isFavorite: row.integer("ZFAVORITE") == 1,
            isHidden: (row.integer("ZHIDDEN") ?? 0) != 0,
            isEdited: (row.integer("ZADJUSTMENTSSTATE") ?? 0) != 0,
            adjustmentTimestamp: row.date("adjustmentTimestamp"),
            isBurst: row.string("ZAVALANCHEUUID") != nil,
            burstCount: row.integer("burstCount"),
            location: PhotosModelConstants.coordinate(row),
            scope: scope,
            sizeBytes: row.integer64("ZORIGINALFILESIZE")
        )
    }
}
