import CoreLocation
import Foundation
import GrannyCore
import Photos

struct PhotoEditPlan {
    let request: PhotosEditRequest
    let date: Date?
    let coordinate: PhotoCoordinate?

    var requiresExtendedEdits: Bool {
        request.caption != nil || request.clearCaption || request.rating != nil || request.clearKeywords
            || !request.addKeywords.isEmpty || !request.removeKeywords.isEmpty
    }

    init(_ request: PhotosEditRequest) throws {
        self.request = request
        guard request.caption == nil || !request.clearCaption else {
            throw PhotosErrorTranslator.usage("Use only one of --caption and --clear-caption.")
        }
        guard request.location == nil || !request.clearLocation else {
            throw PhotosErrorTranslator.usage("Use only one of --location and --clear-location.")
        }
        if let rating = request.rating, !(0...5).contains(rating) {
            throw PhotosErrorTranslator.usage("Supply a --rating from 0 through 5.")
        }
        date = try request.creationDate.map { value in
            let parser = ISO8601DateFormatter()
            if let date = parser.date(from: value) { return date }
            parser.formatOptions.insert(.withFractionalSeconds)
            guard let date = parser.date(from: value) else {
                throw PhotosErrorTranslator.usage("Supply --date as an ISO 8601 timestamp.")
            }
            return date
        }
        coordinate = try request.location.map { value in
            let parts = value.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let latitude = Double(parts[0]), let longitude = Double(parts[1]),
                  (-90...90).contains(latitude), (-180...180).contains(longitude) else {
                throw PhotosErrorTranslator.usage("Supply --location as latitude,longitude in degrees.")
            }
            return PhotoCoordinate(latitude: latitude, longitude: longitude)
        }
        guard requiresExtendedEdits || request.favorite != nil || request.hidden != nil || date != nil
                || coordinate != nil || request.clearLocation else {
            throw PhotosErrorTranslator.usage("Specify at least one field to edit.")
        }
    }

    func mutation(_ id: String) -> PhotoEngineAssetMutation {
        PhotoEngineAssetMutation(id: id, favorite: request.favorite, hidden: request.hidden, creationDate: date,
                                 location: coordinate, clearLocation: request.clearLocation, caption: request.caption,
                                 clearCaption: request.clearCaption, rating: request.rating,
                                 addKeywords: request.addKeywords, removeKeywords: request.removeKeywords,
                                 clearKeywords: request.clearKeywords)
    }

    func receipt(_ asset: PhotoEngineAssetRecord) -> PhotoEditReceipt {
        let before = asset.snapshot
        var keywords = request.clearKeywords ? [] : before.keywords
        keywords.removeAll { request.removeKeywords.contains($0) }
        for keyword in request.addKeywords where !keywords.contains(keyword) { keywords.append(keyword) }
        let after = PhotoEditableSnapshot(
            isFavorite: request.favorite ?? before.isFavorite, isHidden: request.hidden ?? before.isHidden,
            creationDate: date ?? before.creationDate,
            location: request.clearLocation ? nil : coordinate ?? before.location,
            caption: request.clearCaption || request.caption == "" ? nil : request.caption ?? before.caption,
            rating: request.rating == 0 ? nil : request.rating ?? before.rating, keywords: keywords
        )
        return PhotoEditReceipt(id: asset.id, dryRun: request.dryRun, changedFields: differences(before, after),
                                before: before, after: after)
    }

    private func differences(_ lhs: PhotoEditableSnapshot, _ rhs: PhotoEditableSnapshot) -> [String] {
        var fields: [String] = []
        if lhs.isFavorite != rhs.isFavorite { fields.append("favorite") }
        if lhs.isHidden != rhs.isHidden { fields.append("hidden") }
        if lhs.creationDate != rhs.creationDate { fields.append("creationDate") }
        if lhs.location != rhs.location { fields.append("location") }
        if lhs.caption != rhs.caption { fields.append("caption") }
        if lhs.rating != rhs.rating { fields.append("rating") }
        if Set(lhs.keywords) != Set(rhs.keywords) { fields.append("keywords") }
        return fields
    }

    func verified(_ actual: PhotoEditableSnapshot, expected: PhotoEditableSnapshot) -> Bool {
        differences(actual, expected).isEmpty
    }
}

// Property preflight and extended setters adapted from swift-photos-automation (MIT).
extension PhotoKitWriteDriver {
    static func applyAssetEdits(
        _ mutations: [PhotoEngineAssetMutation],
        refetch: @Sendable ([String]) throws -> [PhotoEngineAssetRecord]
    ) async throws -> [PhotoEngineAssetRecord] {
        let ids = mutations.map(\.id)
        let assets = try fetchAssets(ids)
        for asset in assets where !asset.canPerform(.properties) {
            throw PhotosErrorTranslator.lockedAsset(asset.localIdentifier)
        }
        try await changes {
            for (asset, mutation) in zip(assets, mutations) {
                let change = PHAssetChangeRequest(for: asset)
                if let favorite = mutation.favorite { change.isFavorite = favorite }
                if let hidden = mutation.hidden { change.isHidden = hidden }
                if let date = mutation.creationDate { change.creationDate = date }
                if let location = mutation.location {
                    change.location = CLLocation(latitude: location.latitude, longitude: location.longitude)
                } else if mutation.clearLocation {
                    change.location = nil
                }
                #if compiler(>=6.4)
                if #available(macOS 27, *) { applyExtended(mutation, asset: asset, change: change) }
                #endif
            }
        }
        guard let records = try? refetch(ids), records.count == ids.count else {
            throw PhotosErrorTranslator.uncertain("the edited Media Assets")
        }
        return records
    }

    #if compiler(>=6.4)
    @available(macOS 27, *)
    private static func applyExtended(
        _ mutation: PhotoEngineAssetMutation, asset: PHAsset, change: PHAssetChangeRequest
    ) {
        if mutation.clearCaption {
            change.caption = "" // PhotoKit treats nil as leaving the caption unchanged.
        } else if let caption = mutation.caption {
            change.caption = caption
        }
        let ratings: [PHAsset.Rating] = [.unset, .one, .two, .three, .four, .five]
        if let rating = mutation.rating, ratings.indices.contains(rating) { change.rating = ratings[rating] }
        let existing = Set(asset.extendedMetadata.keywords)
        var desired = mutation.clearKeywords ? [] : existing.subtracting(mutation.removeKeywords)
        desired.formUnion(mutation.addKeywords)
        for keyword in existing.subtracting(desired) { change.removeKeyword(keyword) }
        for keyword in desired.subtracting(existing) { change.addKeyword(keyword) }
    }
    #endif
}
