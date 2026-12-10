// Copyright (c) 2026 Chris Hall
// PhotoKit change-request result handling adapted from swift-photos-automation (MIT).
import Foundation
import SmithCore
import os
import Photos
import UniformTypeIdentifiers

/// Production `PhotoKit` adapter targeting `PHPhotoLibrary.shared()` on the System Photo Library.
public struct LivePhotosLibraryEngine: PhotosLibraryEngine {
    public init() {}

    public func authorizationStatus() -> PhotosAccessStatus {
        CobblePhotosDomain.authorizationStatus()
    }

    public func verifySystemLibraryAvailable() throws {
        if let unavailError = PHPhotoLibrary.shared().unavailabilityReason {
            throw SmithError(
                code: "library_identity_unverified",
                message: "System Photo Library is currently unavailable in PhotoKit: "
                    + unavailError.localizedDescription,
                exitCode: .permissionOrGuardBlocked
            )
        }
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
    ) async throws {
        try await PhotoKitResourceExporter.stream(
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
        timeoutSeconds: Double,
        maxDimension: Int?
    ) async throws -> PhotoPreviewRenderResult {
        try await PhotoKitPreviewExporter.render(
            assetID: assetID,
            allowNetwork: allowNetwork,
            timeoutSeconds: timeoutSeconds,
            maxDimension: maxDimension.map { CGFloat($0) } ?? PhotoKitPreviewExporter.maxDimension
        )
    }

    /// PhotoKit runs the change block on its own queue. Publish placeholder IDs only after commit.
    /// A block can reject preflight before staging its first change.
    func changes<Value: Sendable>(
        _ stage: @escaping @Sendable () throws(SmithError) -> Value
    ) async throws -> Value {
        let result = OSAllocatedUnfairLock(initialState: Optional<Result<Value, SmithError>>.none)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let staged = Result(catching: stage)
                result.withLock { $0 = staged }
            }
        } catch {
            throw PhotosErrorTranslator.translate(error)
        }
        guard let staged = result.withLock({ $0 }) else {
            throw PhotosErrorTranslator.uncertain("the PhotoKit transaction")
        }
        return try staged.get()
    }

    private static func mapAsset(_ asset: PHAsset) -> PhotoEngineAssetRecord {
        let uuid = PhotosLibraryIdentityBridge.assetUUID(asset.localIdentifier)
        let resources = PHAssetResource.assetResources(for: asset)
        let hasAdjustment = asset.hasAdjustments || resources.contains {
            $0.type == .adjustmentData || $0.type == .fullSizePhoto || $0.type == .fullSizeVideo
        }

        let mappedResources = resources.enumerated().map { index, resource in
            descriptor(for: resource, uuid: uuid, index: index)
        }
        var record = PhotoEngineAssetRecord(
            id: uuid,
            isEdited: hasAdjustment,
            isLivePhoto: asset.mediaSubtypes.contains(.photoLive),
            isRawPair: resources.contains { $0.type == .photo }
                && mappedResources.contains { $0.role == "raw_alternate" },
            canEditProperties: asset.canPerform(.properties),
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
        let ext = asset.extendedMetadata
        let caption = ext.caption.flatMap { $0.isEmpty ? nil : $0 }
        return PhotoEditableSnapshot(
            isFavorite: asset.isFavorite,
            isHidden: asset.isHidden,
            creationDate: asset.creationDate,
            location: coord,
            caption: caption,
            rating: Self.starRating(from: asset.rating),
            keywords: ext.keywords
        )
    }

    static func descriptor(for resource: PHAssetResource, uuid: String, index: Int) -> PhotoEngineResourceDescriptor {
        let filename = resource.filename
            ?? "\(uuid)_\(index).\(resource.contentType.preferredFilenameExtension ?? "bin")"
        return PhotoEngineResourceDescriptor(resourceId: "\(index):\(resource.type.rawValue):\(filename)",
                                             role: roleName(for: resource), filename: filename)
    }

    static func roleName(for resource: PHAssetResource) -> String {
        switch resource.type {
        case .photo: "photo"
        case .video: "video"
        case .pairedVideo: "paired_video"
        case .alternatePhoto:
            resource.contentType.conforms(to: .rawImage) ? "raw_alternate" : "other"
        case .fullSizePhoto: "full_size_photo"
        case .fullSizeVideo: "full_size_video"
        case .fullSizePairedVideo: "full_size_paired_video"
        case .adjustmentData: "adjustment_data"
        default: "other"
        }
    }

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
}
