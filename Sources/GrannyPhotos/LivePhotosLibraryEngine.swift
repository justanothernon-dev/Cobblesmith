import Foundation
import GrannyCore
import Photos
import UniformTypeIdentifiers

/// Production `PhotoKit` adapter targeting `PHPhotoLibrary.shared()` on the System Photo Library.
public struct LivePhotosLibraryEngine: PhotosLibraryEngine {
    public init() {}

    public func authorizationStatus() -> PhotosAccessStatus {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized:
            return .granted
        case .limited:
            return .limited
        case .restricted:
            return .restricted
        case .notDetermined:
            return PHPhotoLibrary.authorizationStatus(for: .addOnly) == .authorized ? .addOnly : .notDetermined
        case .denied:
            return PHPhotoLibrary.authorizationStatus(for: .addOnly) == .authorized ? .addOnly : .denied
        @unknown default:
            return .restricted
        }
    }

    public func verifySystemLibraryBridge(systemLibraryURL: URL, sampledSQLiteAssetIDs: [String]) throws {
        if let unavailError = PHPhotoLibrary.shared().unavailabilityReason {
            throw GrannyError(
                code: "library_identity_unverified",
                message: "System Photo Library is currently unavailable in PhotoKit: "
                    + unavailError.localizedDescription,
                exitCode: .permissionOrGuardBlocked
            )
        }
        let options = PHFetchOptions()
        // macOS omits Touch ID–locked assets even when requested. Compare visible personal and synced assets.
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = true
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeiTunesSynced]
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let assets = PHAsset.fetchAssets(with: options)
        let sqliteSample = Set(sampledSQLiteAssetIDs)
        let fetched = PhotoKitAssetLookup.find(Array(sqliteSample), options: options).compactMap { $0 }
        guard Set(fetched.map { PhotosLibraryIdentityBridge.assetUUID($0.localIdentifier) }) == sqliteSample else {
            throw PhotosLibraryIdentityBridge.unverified
        }
        let sampleSize = min(25, assets.count)
        let indices = Set(0..<sampleSize).union((assets.count - sampleSize)..<assets.count)
        let ids = Set(indices.map { PhotosLibraryIdentityBridge.assetUUID(assets.object(at: $0).localIdentifier) })
        try PhotosLibraryIdentityBridge.verifySQLite(in: systemLibraryURL, photoKitCount: assets.count, ids: ids)
    }

    public func supportsMacOS27ExtendedEdits(operatingSystemVersion: OperatingSystemVersion) -> Bool {
        #if compiler(>=6.4)
        if #available(macOS 27, *), operatingSystemVersion.majorVersion >= 27 {
            return true
        }
        return false
        #else
        _ = operatingSystemVersion
        return false
        #endif
    }

    public func fetchAssets(ids: [String]) throws -> [PhotoEngineAssetRecord] {
        PhotoKitAssetLookup.find(ids, prefetchMetadata: true).compactMap { $0.map(Self.mapAsset) }
    }

    public func streamResource(
        assetID: String,
        resourceID: String,
        destinationURL: URL,
        allowNetwork: Bool,
        timeoutSeconds: Double
    ) async throws -> Bool {
        try await PhotoKitExportDriver.streamResource(
            assetID: assetID,
            resourceID: resourceID,
            destinationURL: destinationURL,
            allowNetwork: allowNetwork,
            timeoutSeconds: timeoutSeconds
        )
    }

    public func renderPreviewJPEG(
        assetID: String,
        allowNetwork: Bool,
        timeoutSeconds: Double
    ) async throws -> PhotoPreviewRenderResult {
        try await PhotoKitExportDriver.renderPreviewJPEG(
            assetID: assetID,
            allowNetwork: allowNetwork,
            timeoutSeconds: timeoutSeconds
        )
    }

    public func fetchAlbums() throws -> [PhotoEngineAlbumRecord] {
        try PhotoKitWriteDriver.fetchAlbums()
    }

    public func createAssets(units: [PhotoCreationUnitInput], targetAlbumID: String?) async throws -> [String] {
        try await PhotoKitWriteDriver.createAssets(units: units, targetAlbumID: targetAlbumID)
    }

    public func applyAssetEdits(_ mutations: [PhotoEngineAssetMutation]) async throws -> [PhotoEngineAssetRecord] {
        try await PhotoKitWriteDriver.applyAssetEdits(mutations, refetch: fetchAssets)
    }

    public func createUserAlbum(title: String) async throws -> PhotoEngineAlbumRecord {
        try await PhotoKitWriteDriver.createUserAlbum(title: title)
    }

    public func addAssets(_ assetIDs: [String], toAlbumID albumID: String) async throws {
        try await PhotoKitWriteDriver.addAssets(assetIDs, toAlbumID: albumID)
    }

    public func removeAssets(_ assetIDs: [String], fromAlbumID albumID: String) async throws {
        try await PhotoKitWriteDriver.removeAssets(assetIDs, fromAlbumID: albumID)
    }

    private static func mapAsset(_ asset: PHAsset) -> PhotoEngineAssetRecord {
        let uuid = PhotosLibraryIdentityBridge.assetUUID(asset.localIdentifier)
        let resources = PHAssetResource.assetResources(for: asset)
        let hasAdjustment = asset.hasAdjustments || resources.contains {
            $0.type == .adjustmentData || $0.type == .fullSizePhoto || $0.type == .fullSizeVideo
        }

        let mappedResources = resources.enumerated().map { idx, res in
            PhotoEngineResourceDescriptor(
                resourceId: "\(idx):\(res.type.rawValue):\(res.originalFilename)",
                role: Self.roleName(for: res),
                filename: res.originalFilename,
                uti: res.uniformTypeIdentifier,
                isLocallyAvailable: true
            )
        }
        var record = PhotoEngineAssetRecord(
            id: uuid,
            isEdited: hasAdjustment,
            isLivePhoto: asset.mediaSubtypes.contains(.photoLive),
            isRawPair: resources.contains { $0.type == .photo }
                && mappedResources.contains { $0.role == "raw_alternate" },
            canEditProperties: asset.canPerform(.properties),
            isCloudShared: asset.sourceType.contains(.typeCloudShared),
            snapshot: snapshot(asset),
            resources: mappedResources
        )
        record.localIdentifier = asset.localIdentifier
        return record
    }

    private static func snapshot(_ asset: PHAsset) -> PhotoEditableSnapshot {
        let coord = asset.location.map {
            PhotoCoordinate(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
        }
        var caption: String?
        var rating: Int?
        var keywords: [String] = []
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            let ext = asset.extendedMetadata
            caption = ext.caption.flatMap { $0.isEmpty ? nil : $0 }
            keywords = ext.keywords
            rating = Self.starRating(from: asset.rating)
        }
        #endif
        return PhotoEditableSnapshot(
            isFavorite: asset.isFavorite,
            isHidden: asset.isHidden,
            creationDate: asset.creationDate,
            location: coord,
            caption: caption,
            rating: rating,
            keywords: keywords
        )
    }

    static func roleName(for resource: PHAssetResource) -> String {
        switch resource.type {
        case .photo: "photo"
        case .video: "video"
        case .pairedVideo: "paired_video"
        case .alternatePhoto:
            UTType(resource.uniformTypeIdentifier)?.conforms(to: .rawImage) == true ? "raw_alternate" : "other"
        case .fullSizePhoto: "full_size_photo"
        case .fullSizeVideo: "full_size_video"
        case .fullSizePairedVideo: "full_size_paired_video"
        case .adjustmentData: "adjustment_data"
        default: "other"
        }
    }

    #if compiler(>=6.4)
    @available(macOS 27, *)
    private static func starRating(from rating: PHAsset.Rating) -> Int? {
        switch rating {
        case .one: 1
        case .two: 2
        case .three: 3
        case .four: 4
        case .five: 5
        default: nil
        }
    }
    #endif
}
