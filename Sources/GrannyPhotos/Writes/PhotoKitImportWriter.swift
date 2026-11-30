import CoreLocation
import Foundation
import GrannyCore
import Photos

// Placeholder capture and paired resource creation adapted from swift-photos-automation (MIT).
extension PhotoKitWriteDriver {
    static func createAssets(units: [PhotoCreationUnitInput], targetAlbumID: String?) async throws -> [String] {
        let album = try targetAlbumID.map { try collection($0, operation: .addContent) }
        let captures = try units.map(ImportCapture.init)
        let ids = try await changes { () throws(GrannyError) -> [String] in
            let placement = album.flatMap { PHAssetCollectionChangeRequest(for: $0) }
            if let album, placement == nil { throw PhotosErrorTranslator.lockedAlbum(album.localIdentifier) }
            let placeholders = captures.compactMap { $0.stage() }
            placement?.addAssets(placeholders as NSArray)
            return placeholders.map { PhotosLibraryIdentityBridge.assetUUID($0.localIdentifier) }
        }
        guard ids.count == units.count else { throw PhotosErrorTranslator.uncertain("the imported Media Assets") }
        return ids
    }
}

private struct ImportCapture {
    let unit: PhotoCreationUnitInput
    let types: [PHAssetResourceType]

    init(_ unit: PhotoCreationUnitInput) throws {
        self.unit = unit
        types = try unit.resources.map { resource in
            switch resource.role {
            case "photo": return .photo
            case "video": return .video
            case "paired_video": return .pairedVideo
            case "raw_alternate": return .alternatePhoto
            default: throw PhotosInputHeader.invalid(resource.fileURL)
            }
        }
        let resourceTypes = types.map { NSNumber(value: $0.rawValue) }
        guard !types.isEmpty, PHAssetCreationRequest.supportsAssetResourceTypes(resourceTypes)
        else { throw PhotosErrorTranslator.usage("Photos cannot import the requested combination of resources.") }
    }

    func stage() -> PHObjectPlaceholder? {
        let request = PHAssetCreationRequest.forAsset()
        if let date = unit.creationDate { request.creationDate = date }
        if let coord = unit.location {
            request.location = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        }
        for (resource, type) in zip(unit.resources, types) {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = resource.originalFilename
            request.addResource(with: type, fileURL: resource.fileURL, options: options)
        }
        return request.placeholderForCreatedAsset
    }
}
