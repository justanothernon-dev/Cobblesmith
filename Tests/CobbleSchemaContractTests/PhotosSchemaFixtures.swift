@testable import CobblePhotos
import Foundation
import SmithCore

/// Invented Photos pages rendered through `SmithRenderer` for schema and byte-budget checks.
enum PhotosSchemaFixtures {
    static func assets(view: OutputView) -> [PhotoAssetSummary] {
        let base = Date(timeIntervalSince1970: 1_796_472_900)
        return [
            summary(
                id: "asset-001", filename: "IMG_1001.HEIC", originalFilename: "Coast_01.HEIC",
                uti: "public.heic", subtypes: ["live"], creationDate: base, title: "Coastline",
                keywords: ["hiking", "outdoors"], rating: 4, isFavorite: true, isHidden: true, burstCount: 3,
                location: PhotoCoordinate(latitude: 37.7749, longitude: -122.4194), originalFileSize: 2_048
            ).with(view: view),
            summary(
                id: "asset-002", filename: "IMG_1002.HEIC", uti: "public.heic",
                creationDate: base.addingTimeInterval(300), keywords: ["sunset"],
                location: PhotoCoordinate(latitude: 37.7751, longitude: -122.419), scope: .sharedAlbum
            ).with(view: view)
        ]
    }

    static func albums(view: OutputView) -> [PhotoAlbumInfo] {
        [PhotoAlbumInfo(
            id: "album-001", title: "Trips", kind: .shared, folderPath: "Family", assetCount: 12, owner: "Sample Owner",
            participants: [PhotoShareParticipant(
                name: "Sample Person", email: "person@example.test", phone: "+15550100", role: "owner",
                isCurrentUser: true
            )]
        ).with(view: view)]
    }

    static func summary(
        id: String, filename: String, originalFilename: String? = nil, mediaKind: String = "image",
        uti: String? = nil, subtypes: [String] = [], creationDate: Date? = nil, title: String? = nil,
        keywords: [String] = [], rating: Int? = nil, isFavorite: Bool = false, isHidden: Bool = false,
        burstCount: Int? = nil, location: PhotoCoordinate? = nil, scope: PhotoAssetScope = .personal,
        originalFileSize: Int64? = nil
    ) -> PhotoAssetSummary {
        PhotoAssetSummary(
            id: id, filename: filename, originalFilename: originalFilename, mediaKind: mediaKind, uti: uti,
            subtypes: subtypes, creationDate: creationDate, width: 4032, height: 3024, duration: nil, title: title,
            caption: nil, keywords: keywords, rating: rating, isFavorite: isFavorite, isHidden: isHidden,
            isEdited: false, isBurst: burstCount != nil, burstCount: burstCount, location: location, scope: scope,
            originalFileSize: originalFileSize
        )
    }

    static func detail(
        id: String, filename: String, originalFilename: String? = nil, uti: String? = nil,
        timezoneName: String? = nil, title: String? = nil, caption: String? = nil, keywords: [String] = [],
        rating: Int? = nil, isFavorite: Bool = false, location: PhotoCoordinate? = nil, view: OutputView
    ) -> PhotoAssetDetail {
        PhotoAssetDetail(
            id: id, filename: filename, originalFilename: originalFilename, mediaKind: "image", uti: uti,
            subtypes: [], creationDate: nil, modificationDate: nil, addedDate: nil, timezoneName: timezoneName,
            timezoneOffsetSeconds: nil, width: nil, height: nil, orientation: nil, duration: nil, title: title,
            caption: caption, keywords: keywords, rating: rating, isFavorite: isFavorite, isHidden: false,
            isEdited: false, location: location, place: nil, albums: [], persons: [], searchLabels: nil,
            sharedComments: [], resources: [], exif: nil, burstId: nil, isBurstPick: false, burstMemberIds: [],
            view: view
        )
    }

    static func person(
        id: String, displayName: String, fullName: String? = nil, detectionKind: PhotoPersonDetectionKind = .human,
        assetCount: Int, isNamed: Bool = true
    ) -> PhotoPersonInfo {
        PhotoPersonInfo(
            id: id, displayName: displayName, fullName: fullName, detectionKind: detectionKind, isFavorite: false,
            favoriteOrder: nil, assetCount: assetCount, isNamed: isNamed, verifiedType: nil, sampleAssetIds: nil
        )
    }

    static func snapshot(isFavorite: Bool) -> PhotoEditableSnapshot {
        PhotoEditableSnapshot(isFavorite: isFavorite, isHidden: false, creationDate: nil, location: nil,
                              caption: nil, rating: nil, keywords: [])
    }

    static func render<Item: Encodable & Sendable>(_ items: [Item], libraryPath: String? = nil) throws -> String {
        let page = SmithPage(
            outcome: SmithOutcome(total: items.count),
            extras: PhotosOutcomeExtras(libraryPath: libraryPath),
            results: items
        )
        let data = try SmithRenderer.renderList(page).stdout
        return String(bytes: data, encoding: .utf8) ?? ""
    }
}
