import CobblePhotos
import Foundation
import SmithCore

/// Invented Photos pages rendered through `SmithRenderer` for schema and byte-budget checks.
enum PhotosSchemaFixtures {
    static func assets(view: OutputView) -> [PhotoAssetSummary] {
        let base = Date(timeIntervalSince1970: 1_796_472_900)
        return [
            PhotoAssetSummary(
                id: "asset-001", filename: "IMG_1001.HEIC", originalFilename: "Coast_01.HEIC", mediaKind: "image",
                uti: "public.heic", subtypes: ["live"], creationDate: base, width: 4032, height: 3024,
                title: "Coastline", keywords: ["hiking", "outdoors"], rating: 4, isFavorite: true, isHidden: true,
                burstCount: 3, location: PhotoCoordinate(latitude: 37.7749, longitude: -122.4194),
                originalFileSize: 2_048
            ).with(view: view),
            PhotoAssetSummary(
                id: "asset-002", filename: "IMG_1002.HEIC", mediaKind: "image", uti: "public.heic",
                creationDate: base.addingTimeInterval(300), width: 4032, height: 3024, keywords: ["sunset"],
                location: PhotoCoordinate(latitude: 37.7751, longitude: -122.419), scope: .sharedAlbum
            ).with(view: view)
        ]
    }

    static func albums(view: OutputView) -> [PhotoAlbumInfo] {
        [PhotoAlbumInfo(
            id: "album-001", title: "Trips", kind: .shared, folderPath: "Family", assetCount: 12, owner: "Sample Owner",
            participants: [PhotoShareParticipant(name: "Sample Person", role: "owner", isCurrentUser: true)]
        ).with(view: view)]
    }

    static func group(_ assets: [PhotoAssetSummary], view: OutputView) -> PhotoDuplicateGroup {
        PhotoDuplicateGroup(keeper: assets[0], extras: [assets[1]], matchKind: .exact, bytesPerCopy: 2_048,
                            reclaimableBytes: 2_048)
    }

    static func render<Item: Encodable & Sendable>(
        _ items: [Item], libraryPath: String? = nil, reclaimable: Int64? = nil
    ) throws -> String {
        let page = SmithPage(
            outcome: SmithOutcome(total: items.count),
            extras: PhotosOutcomeExtras(libraryPath: libraryPath, totalReclaimableBytes: reclaimable),
            results: items
        )
        let data = try SmithRenderer.renderList(page).stdout
        return String(bytes: data, encoding: .utf8) ?? ""
    }
}
