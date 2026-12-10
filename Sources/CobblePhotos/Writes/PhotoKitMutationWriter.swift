// Copyright (c) 2026 Chris Hall
import CoreLocation
import Foundation
import SmithCore
import Photos

// Property preflight and extended setters adapted from swift-photos-automation (MIT).
extension LivePhotosLibraryEngine {
    public func applyAssetEdits(
        _ patches: [(localIdentifier: String, patch: PhotoEditPatch)]
    ) async throws -> [PhotoEngineAssetRecord] {
        let ids = patches.map(\.localIdentifier)
        let assets = try PhotoKitAssetLookup.require(ids, prefetchMetadata: patches.contains { $0.patch.clearKeywords })
        for asset in assets where !asset.canPerform(.properties) {
            throw PhotosErrorTranslator.lockedAsset(asset.localIdentifier)
        }
        try await changes {
            for (asset, entry) in zip(assets, patches) {
                let patch = entry.patch
                let change = PHAssetChangeRequest(for: asset)
                if let favorite = patch.favorite { change.isFavorite = favorite }
                if let hidden = patch.hidden { change.isHidden = hidden }
                if let date = patch.creationDate { change.creationDate = date }
                if let location = patch.location {
                    change.location = CLLocation(latitude: location.latitude, longitude: location.longitude)
                } else if patch.clearLocation {
                    change.location = nil
                }
                Self.applyExtended(patch, asset: asset, change: change)
            }
        }
        guard let records = try? fetchAssets(ids: ids), records.count == ids.count else {
            throw PhotosErrorTranslator.uncertain("the edited Media Assets")
        }
        return records
    }

    private static let ratings: [PHAsset.Rating] = [.unset, .one, .two, .three, .four, .five]

    private static func applyExtended(
        _ patch: PhotoEditPatch, asset: PHAsset, change: PHAssetChangeRequest
    ) {
        if patch.clearCaption {
            // Live macOS 27.2.1 leaves the caption unchanged on nil despite the SDK header comment.
            change.caption = ""
        } else if let caption = patch.caption {
            change.caption = caption
        }
        if let rating = patch.rating { change.rating = ratings[rating] }
        // PhotoKit ignores redundant keyword operations. A keyword requested both ways ends up added.
        let additions = Set(patch.addKeywords)
        let removals = patch.clearKeywords ? asset.extendedMetadata.keywords : patch.removeKeywords
        for keyword in removals where !additions.contains(keyword) { change.removeKeyword(keyword) }
        for keyword in additions { change.addKeyword(keyword) }
    }
}
