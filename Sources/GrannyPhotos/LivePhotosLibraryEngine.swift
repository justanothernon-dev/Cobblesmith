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
        guard FileManager.default.fileExists(
            atPath: systemLibraryURL.appendingPathComponent("database/Photos.sqlite").path
        ) else {
            throw GrannyError(
                code: "library_identity_unverified",
                message: "Resolved System Photo Library bundle is missing database/Photos.sqlite.",
                exitCode: .permissionOrGuardBlocked
            )
        }
        if let unavailError = PHPhotoLibrary.shared().unavailabilityReason {
            throw GrannyError(
                code: "library_identity_unverified",
                message: "System Photo Library is currently unavailable in PhotoKit: "
                    + unavailError.localizedDescription,
                exitCode: .permissionOrGuardBlocked
            )
        }
        guard !sampledSQLiteAssetIDs.isEmpty else { return }
        let localIDs = sampledSQLiteAssetIDs.map { "\($0)/L0/001" }
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAllBurstAssets = true
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: localIDs, options: options)
        if fetched.count == 0 {
            throw GrannyError(
                code: "library_identity_unverified",
                message: "Resolved SQLite bundle asset IDs did not match PHPhotoLibrary.shared().",
                exitCode: .permissionOrGuardBlocked,
                remediation: "Open Apple Photos > Settings > General and confirm Use as System Photo Library."
            )
        }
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
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAllBurstAssets = true
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            options.prefetchAssetExtendedMetadata = true
        }
        #endif
        let normalizedMap = ids.map { raw -> (String, String) in
            let uuid = PhotosLibraryIdentityBridge.assetUUID(raw)
            let localID = raw.contains("/L0/") ? raw : "\(uuid)/L0/001"
            return (uuid, localID)
        }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: normalizedMap.map(\.1), options: options)
        var recordsByUUID: [String: PhotoEngineAssetRecord] = [:]
        fetched.enumerateObjects { asset, _, _ in
            let record = Self.mapAsset(asset)
            recordsByUUID[record.id] = record
        }
        return normalizedMap.compactMap { recordsByUUID[$0.0] }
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
        let hasAdjustment = resources.contains {
            $0.type == .adjustmentData || $0.type == .fullSizePhoto || $0.type == .fullSizeVideo
        }
        let hasRawAlt = resources.contains {
            $0.type == .alternatePhoto || UTType($0.uniformTypeIdentifier)?.conforms(to: .rawImage) == true
        }
        let mappedResources = resources.enumerated().map { idx, res in
            PhotoEngineResourceDescriptor(
                resourceId: "\(idx):\(res.type.rawValue):\(res.originalFilename)",
                role: Self.roleName(for: res.type),
                filename: res.originalFilename,
                uti: res.uniformTypeIdentifier,
                isLocallyAvailable: true
            )
        }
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
        let snap = PhotoEditableSnapshot(
            isFavorite: asset.isFavorite,
            isHidden: asset.isHidden,
            creationDate: asset.creationDate,
            location: coord,
            caption: caption,
            rating: rating,
            keywords: keywords
        )
        return PhotoEngineAssetRecord(
            id: uuid,
            isEdited: hasAdjustment,
            isLivePhoto: asset.mediaSubtypes.contains(.photoLive),
            isRawPair: hasRawAlt,
            canEditProperties: asset.canPerform(.properties),
            isCloudShared: asset.sourceType.contains(.typeCloudShared),
            snapshot: snap,
            resources: mappedResources
        )
    }

    private static func roleName(for type: PHAssetResourceType) -> String {
        switch type {
        case .photo: "photo"
        case .video: "video"
        case .pairedVideo: "paired_video"
        case .alternatePhoto: "raw_alternate"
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
