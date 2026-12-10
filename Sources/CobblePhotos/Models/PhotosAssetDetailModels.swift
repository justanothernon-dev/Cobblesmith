import Foundation
import SmithCore

/// Normalized top-left rectangle (`[0, 1]`) and optional pixel coordinates in displayed orientation.
public struct PhotoBoundingBox: Codable, Sendable, Equatable {
    public let originX: Double
    public let originY: Double
    public let width: Double
    public let height: Double
    public let pixelX: Int?
    public let pixelY: Int?
    public let pixelWidth: Int?
    public let pixelHeight: Int?
}

/// Recognized subject classification from `ZPERSON` / `ZDETECTEDFACE`.
public enum PhotoPersonDetectionKind: String, Codable, Sendable, Equatable, CaseIterable {
    case human
    case dog
    case cat
    case pet
    case unknown
}

/// Named Person or unnamed Face Cluster returned by `cobble photos people`.
public struct PhotoPersonInfo: Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let fullName: String?
    public let detectionKind: PhotoPersonDetectionKind
    public let isFavorite: Bool
    public let favoriteOrder: Int?
    public let assetCount: Int
    public let isNamed: Bool
    public let verifiedType: String?
    public let sampleAssetIds: [String]?
}

/// Face or pet body detection on a Media Asset in `cobble photos get <id>`.
public struct PhotoDetectedPerson: Codable, Sendable, Equatable {
    public let personId: String?
    public let displayName: String?
    public let detectionKind: PhotoPersonDetectionKind
    public let faceBox: PhotoBoundingBox?
    public let bodyBox: PhotoBoundingBox?
    public let clusterId: String?
}

/// Locally decoded reverse-geocoded place hierarchy from `ZREVERSELOCATIONDATA`.
public struct PhotoPlaceInfo: Sendable, Equatable {
    public let name: String?
    public let addressString: String?
    public let subLocality: String?
    public let locality: String?
    public let subAdministrativeArea: String?
    public let administrativeArea: String?
    public let postalCode: String?
    public let country: String?
    public let isoCountryCode: String?
    public let isHome: Bool
}

/// Search-index scene, landmark, document-type, and Live Text OCR labels from `psi.sqlite` or `leo.sqlite`.
public struct PhotoSearchLabels: Sendable, Equatable {
    public let labels: [String], richLabels: [String], landmarks: [String]
    public let detectedText: [String], documentTypes: [String]
}

/// Participant in an iCloud Shared Album (`ZSHARE` / `ZSHAREPARTICIPANT`).
public struct PhotoShareParticipant: Sendable, Equatable {
    public let name: String?
    public let email: String?
    public let phone: String?
    public let role: String
    public let isCurrentUser: Bool
}

/// Like or comment entry on an iCloud Shared Album Media Asset (`ZCLOUDSHAREDCOMMENT`).
public struct PhotoSharedComment: Sendable, Equatable, Identifiable {
    public let id: String
    public let isLike: Bool
    public let text: String?
    public let author: String?
    public let isMine: Bool
    public let createdAt: Date?
}

/// Local vs. cloud availability of an underlying Media Asset resource.
public enum PhotoResourceAvailability: String, Codable, Sendable, Equatable {
    case local
    case remote
    case unavailable
}

/// Single underlying file/stream belonging to a Media Asset (`ZINTERNALRESOURCE` / bundle inspection).
public struct PhotoResourceItem: Encodable, Sendable, Equatable {
    public let role: String
    public let uti: String?
    public let byteSize: Int64?
    public let availability: PhotoResourceAvailability
}

/// Full Media Asset record returned by `cobble photos get <id>`.
public struct PhotoAssetDetail: Sendable, Equatable, Identifiable {
    public let id: String
    public let filename: String
    public let originalFilename: String?
    public let mediaKind: String
    public let uti: String?
    public let subtypes: [String]
    public let creationDate: Date?
    public let modificationDate: Date?
    public let addedDate: Date?
    public let timezoneName: String?
    public let timezoneOffsetSeconds: Int?
    public let width: Int?
    public let height: Int?
    public let orientation: Int?
    public let duration: Double?
    public let title: String?
    public let caption: String?
    public let keywords: [String]
    public let rating: Int?
    public let isFavorite: Bool
    public let isHidden: Bool
    public let isEdited: Bool
    public let location: PhotoCoordinate?
    public let place: PhotoPlaceInfo?
    public let albums: [String]
    public let persons: [PhotoDetectedPerson]
    public let searchLabels: PhotoSearchLabels?
    public let sharedComments: [PhotoSharedComment]
    public let resources: [PhotoResourceItem]
    public let exif: PhotoEXIFInfo?
    public let burstId: String?
    public let isBurstPick: Bool
    public let burstMemberIds: [String]
    public let view: OutputView
}

func nonEmpty(_ value: String?) -> String? {
    guard let value, !value.isEmpty else { return nil }
    return value
}

extension PhotoPersonInfo: Encodable {
    private enum CodingKeys: String, CodingKey {
        case id, displayName, fullName, detectionKind, isFavorite, favoriteOrder
        case assetCount, isNamed, verifiedType, sampleAssetIds
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        try box.encode(displayName, forKey: .displayName)
        try box.encodeIfPresent(nonEmpty(fullName), forKey: .fullName)
        try box.encode(detectionKind, forKey: .detectionKind)
        if isFavorite { try box.encode(true, forKey: .isFavorite) }
        try box.encodeIfPresent(favoriteOrder, forKey: .favoriteOrder)
        try box.encode(assetCount, forKey: .assetCount)
        try box.encode(isNamed, forKey: .isNamed)
        try box.encodeIfPresent(nonEmpty(verifiedType), forKey: .verifiedType)
        if let sampleAssetIds, !sampleAssetIds.isEmpty { try box.encode(sampleAssetIds, forKey: .sampleAssetIds) }
    }
}

extension PhotoPlaceInfo: Encodable {
    private enum CodingKeys: String, CodingKey {
        case name, addressString, subLocality, locality, subAdministrativeArea
        case administrativeArea, postalCode, country, isoCountryCode, isHome
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encodeIfPresent(nonEmpty(name), forKey: .name)
        try box.encodeIfPresent(nonEmpty(addressString), forKey: .addressString)
        try box.encodeIfPresent(nonEmpty(subLocality), forKey: .subLocality)
        try box.encodeIfPresent(nonEmpty(locality), forKey: .locality)
        try box.encodeIfPresent(nonEmpty(subAdministrativeArea), forKey: .subAdministrativeArea)
        try box.encodeIfPresent(nonEmpty(administrativeArea), forKey: .administrativeArea)
        try box.encodeIfPresent(nonEmpty(postalCode), forKey: .postalCode)
        try box.encodeIfPresent(nonEmpty(country), forKey: .country)
        try box.encodeIfPresent(nonEmpty(isoCountryCode), forKey: .isoCountryCode)
        if isHome { try box.encode(true, forKey: .isHome) }
    }
}

extension PhotoSearchLabels: Encodable {
    private enum CodingKeys: String, CodingKey {
        case labels, richLabels, landmarks, detectedText, documentTypes
    }

    public var isEmpty: Bool {
        labels.isEmpty && richLabels.isEmpty && landmarks.isEmpty
            && detectedText.isEmpty && documentTypes.isEmpty
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        if !labels.isEmpty { try box.encode(labels, forKey: .labels) }
        if !richLabels.isEmpty { try box.encode(richLabels, forKey: .richLabels) }
        if !landmarks.isEmpty { try box.encode(landmarks, forKey: .landmarks) }
        if !detectedText.isEmpty { try box.encode(detectedText, forKey: .detectedText) }
        if !documentTypes.isEmpty { try box.encode(documentTypes, forKey: .documentTypes) }
    }
}

extension PhotoShareParticipant: Encodable {
    private enum CodingKeys: String, CodingKey { case name, email, phone, role, isCurrentUser }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encodeIfPresent(nonEmpty(name), forKey: .name)
        try box.encodeIfPresent(nonEmpty(email), forKey: .email)
        try box.encodeIfPresent(nonEmpty(phone), forKey: .phone)
        try box.encode(role, forKey: .role)
        if isCurrentUser { try box.encode(true, forKey: .isCurrentUser) }
    }
}

extension PhotoSharedComment: Encodable {
    private enum CodingKeys: String, CodingKey { case id, isLike, text, author, isMine, createdAt }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        try box.encode(isLike, forKey: .isLike)
        try box.encodeIfPresent(nonEmpty(text), forKey: .text)
        try box.encodeIfPresent(nonEmpty(author), forKey: .author)
        if isMine { try box.encode(true, forKey: .isMine) }
        try box.encodeIfPresent(createdAt, forKey: .createdAt)
    }
}

extension PhotoAssetDetail: Encodable {
    private enum CodingKeys: String, CodingKey {
        case id, filename, originalFilename, mediaKind, uti, subtypes, creationDate, modificationDate
        case addedDate, timezoneName, timezoneOffsetSeconds, width, height, orientation, duration
        case title, caption, keywords, rating, isFavorite, isHidden, isEdited, location, place
        case albums, persons, searchLabels, sharedComments, resources, exif
        case burstId, isBurstPick, burstMemberIds
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        try box.encode(filename, forKey: .filename)
        if let originalFilename = nonEmpty(originalFilename), originalFilename != filename {
            try box.encode(originalFilename, forKey: .originalFilename)
        }
        try box.encode(mediaKind, forKey: .mediaKind)
        if !subtypes.isEmpty { try box.encode(subtypes, forKey: .subtypes) }
        try box.encodeIfPresent(creationDate, forKey: .creationDate)
        try box.encodeIfPresent(modificationDate, forKey: .modificationDate)
        try box.encodeIfPresent(addedDate, forKey: .addedDate)
        try box.encodeIfPresent(nonEmpty(timezoneName), forKey: .timezoneName)
        try box.encodeIfPresent(timezoneOffsetSeconds, forKey: .timezoneOffsetSeconds)
        try box.encodeIfPresent(width, forKey: .width)
        try box.encodeIfPresent(height, forKey: .height)
        try box.encodeIfPresent(orientation, forKey: .orientation)
        try box.encodeIfPresent(duration, forKey: .duration)
        try box.encodeIfPresent(nonEmpty(title), forKey: .title)
        try box.encodeIfPresent(nonEmpty(caption), forKey: .caption)
        if isFavorite { try box.encode(true, forKey: .isFavorite) }
        if isEdited { try box.encode(true, forKey: .isEdited) }
        if !albums.isEmpty { try box.encode(albums, forKey: .albums) }
        if let burstId = nonEmpty(burstId) {
            try box.encode(burstId, forKey: .burstId)
            try box.encode(isBurstPick, forKey: .isBurstPick)
        }
        guard view == .full else { return }
        try encodeFullFields(into: &box)
    }

    private func encodeFullFields(into box: inout KeyedEncodingContainer<CodingKeys>) throws {
        try box.encodeIfPresent(nonEmpty(uti), forKey: .uti)
        if !keywords.isEmpty { try box.encode(keywords, forKey: .keywords) }
        try box.encodeIfPresent(rating, forKey: .rating)
        if isHidden { try box.encode(true, forKey: .isHidden) }
        try box.encodeIfPresent(location, forKey: .location)
        try box.encodeIfPresent(place, forKey: .place)
        if !persons.isEmpty { try box.encode(persons, forKey: .persons) }
        if let searchLabels, !searchLabels.isEmpty { try box.encode(searchLabels, forKey: .searchLabels) }
        if !sharedComments.isEmpty { try box.encode(sharedComments, forKey: .sharedComments) }
        if !resources.isEmpty { try box.encode(resources, forKey: .resources) }
        try box.encodeIfPresent(exif, forKey: .exif)
        if !burstMemberIds.isEmpty { try box.encode(burstMemberIds, forKey: .burstMemberIds) }
    }
}
