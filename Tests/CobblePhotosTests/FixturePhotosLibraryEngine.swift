import Foundation
import SmithCore
import CobblePhotos

final class FixturePhotosLibraryEngine: PhotosLibraryEngine, @unchecked Sendable {
    private let lock = NSLock()
    var authStatus: PhotosAccessStatus
    var failBridgeVerification: Bool
    var assetsByID: [String: PhotoEngineAssetRecord]
    var resourceBytesByKey: [String: Data]
    var previewResultByID: [String: PhotoPreviewRenderResult]
    var simulatedStreamDelaySeconds: Double = 0
    var simulatedPreviewDelaySeconds: Double = 0
    var failPostCommitReadback = false
    var simulatedErrorByAssetID: [String: Error] = [:]
    var albumsByID: [String: PhotoEngineAlbumRecord]

    private(set) var cancelledResourceRequests: [String] = []
    private(set) var cancelledPreviewRequests: [String] = []
    private(set) var createdUnitsLog: [(units: [PhotoCreationUnitInput], albumID: String?)] = []
    private(set) var appliedMutationsLog: [[PhotoEngineAssetMutation]] = []
    private(set) var deletedAssetIDs: [String] = []
    private var nextCreatedCounter = 1

    init(
        authStatus: PhotosAccessStatus = .granted,
        failBridgeVerification: Bool = false,
        assets: [PhotoEngineAssetRecord] = [],
        resourceBytesByKey: [String: Data] = [:],
        previewResultByID: [String: PhotoPreviewRenderResult] = [:],
        albums: [PhotoEngineAlbumRecord] = []
    ) {
        self.authStatus = authStatus
        self.failBridgeVerification = failBridgeVerification
        self.assetsByID = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })
        self.resourceBytesByKey = resourceBytesByKey
        self.previewResultByID = previewResultByID
        self.albumsByID = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0) })
    }

    func authorizationStatus() -> PhotosAccessStatus {
        lock.withLock { authStatus }
    }

    func verifySystemLibraryBridge(systemLibraryURL: URL, sampledSQLiteAssetIDs: [String]) throws {
        _ = (systemLibraryURL, sampledSQLiteAssetIDs)
        let shouldFail = lock.withLock { failBridgeVerification }
        if shouldFail {
            throw SmithError(
                code: "library_identity_unverified",
                message: "Could not verify PhotoKit System Photo Library identity.",
                exitCode: .permissionOrGuardBlocked
            )
        }
    }

    func fetchAssets(ids: [String]) throws -> [PhotoEngineAssetRecord] {
        lock.withLock {
            ids.compactMap { raw in
                let normalized = Self.normalizeUUID(raw)
                return assetsByID[normalized]
            }
        }
    }

    func streamResource(
        assetID: String,
        resourceID: String,
        destinationURL: URL,
        allowNetwork: Bool,
        timeoutSeconds: Double
    ) async throws -> Bool {
        let normalized = Self.normalizeUUID(assetID)
        if let injected = lock.withLock({ simulatedErrorByAssetID[normalized] }) {
            throw injected
        }
        guard let asset = lock.withLock({ assetsByID[normalized] }),
              let descriptor = asset.resources.first(where: { $0.resourceId == resourceID }) else {
            throw NSError(domain: "PHPhotosErrorDomain", code: 3303, userInfo: nil)
        }
        if !descriptor.isLocallyAvailable && !allowNetwork {
            throw SmithError(
                code: "icloud_download_required",
                message: "Resource \(descriptor.role) for \(normalized) is stored in iCloud.",
                exitCode: .permissionOrGuardBlocked,
                remediation: "Re-run with --download to fetch original media from iCloud."
            )
        }
        let delay = lock.withLock { simulatedStreamDelaySeconds }
        if delay > timeoutSeconds {
            lock.withLock { cancelledResourceRequests.append("\(normalized):\(resourceID)") }
            throw SmithError(
                code: "icloud_download_timed_out",
                message: "Timed out downloading resource \(resourceID) from iCloud.",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        let key = "\(normalized):\(resourceID)"
        let payload = lock.withLock { resourceBytesByKey[key] } ?? Data("fixture-\(key)".utf8)
        try payload.write(to: destinationURL, options: .atomic)
        return !descriptor.isLocallyAvailable && allowNetwork
    }

    func renderPreviewJPEG(
        assetID: String,
        allowNetwork: Bool,
        timeoutSeconds: Double
    ) async throws -> PhotoPreviewRenderResult {
        let normalized = Self.normalizeUUID(assetID)
        if let injected = lock.withLock({ simulatedErrorByAssetID[normalized] }) {
            throw injected
        }
        let delay = lock.withLock { simulatedPreviewDelaySeconds }
        if delay > timeoutSeconds {
            lock.withLock { cancelledPreviewRequests.append(normalized) }
            throw SmithError(
                code: "icloud_download_timed_out",
                message: "Timed out rendering preview from iCloud.",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        if let configured = lock.withLock({ previewResultByID[normalized] }) {
            if configured.downloadedFromCloud && !allowNetwork {
                throw SmithError(
                    code: "icloud_download_required",
                    message: "Preview for \(normalized) requires iCloud download.",
                    exitCode: .permissionOrGuardBlocked
                )
            }
            return configured
        }
        return PhotoPreviewRenderResult(jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]), degraded: false)
    }

    private(set) var memberFetches: [String] = []

    /// Lightweight listing, like the live engine: membership is fetched per Album.
    func fetchAlbums() throws -> [PhotoEngineAlbumRecord] {
        lock.withLock {
            albumsByID.values.sorted { $0.id < $1.id }.map {
                PhotoEngineAlbumRecord(id: $0.id, title: $0.title, folderPath: $0.folderPath,
                                       isEditableUserAlbum: $0.isEditableUserAlbum)
            }
        }
    }

    func fetchAlbumMembers(albumID: String) throws -> [String]? {
        lock.withLock {
            memberFetches.append(albumID)
            return albumsByID[albumID]?.memberAssetIds
        }
    }

    func createAssets(units: [PhotoCreationUnitInput], targetAlbumID: String?) async throws -> [String] {
        try lock.withLock {
            createdUnitsLog.append((units: units, albumID: targetAlbumID))
            var createdIDs: [String] = []
            for unit in units {
                let id = String(format: "90000000-0000-0000-0000-%012d", nextCreatedCounter)
                nextCreatedCounter += 1
                createdIDs.append(id)
                if !failPostCommitReadback {
                    assetsByID[id] = PhotoEngineAssetRecord(
                        id: id,
                        isLivePhoto: unit.unitKind == "live_pair",
                        isRawPair: unit.unitKind == "raw_pair",
                        snapshot: PhotoEditableSnapshot(creationDate: unit.creationDate, location: unit.location)
                    )
                    if let targetAlbumID, var album = albumsByID[targetAlbumID] {
                        album = PhotoEngineAlbumRecord(
                            id: album.id, title: album.title, folderPath: album.folderPath,
                            isEditableUserAlbum: album.isEditableUserAlbum,
                            memberAssetIds: album.memberAssetIds + [id]
                        )
                        albumsByID[targetAlbumID] = album
                    }
                }
            }
            if failPostCommitReadback {
                throw SmithError(
                    code: "uncertain_write",
                    message: "Created assets committed but post-commit verification could not read them back.",
                    exitCode: .runtimeOrUncertainFailure,
                    retrySafe: false
                )
            }
            return createdIDs
        }
    }

    func applyAssetEdits(_ mutations: [PhotoEngineAssetMutation]) async throws -> [PhotoEngineAssetRecord] {
        try lock.withLock {
            for mutation in mutations {
                if let err = simulatedErrorByAssetID[mutation.id] { throw err }
            }
            appliedMutationsLog.append(mutations)
            var updated: [PhotoEngineAssetRecord] = []
            for mutation in mutations {
                guard let current = assetsByID[mutation.id] else { continue }
                let snap = Self.apply(mutation: mutation, to: current.snapshot)
                let nextRecord = PhotoEngineAssetRecord(
                    id: current.id, isEdited: current.isEdited, isLivePhoto: current.isLivePhoto,
                    isRawPair: current.isRawPair, canEditProperties: current.canEditProperties,
                    isCloudShared: current.isCloudShared, snapshot: snap, resources: current.resources
                )
                assetsByID[mutation.id] = nextRecord
                updated.append(nextRecord)
            }
            if failPostCommitReadback {
                throw SmithError(
                    code: "uncertain_write",
                    message: "Asset edits committed in PhotoKit, but post-commit readback failed.",
                    exitCode: .runtimeOrUncertainFailure,
                    retrySafe: false
                )
            }
            return updated
        }
    }

    func createUserAlbum(title: String) async throws -> PhotoEngineAlbumRecord {
        lock.withLock {
            let id = String(format: "A9000000-0000-0000-0000-%012d", nextCreatedCounter)
            nextCreatedCounter += 1
            let record = PhotoEngineAlbumRecord(id: id, title: title, isEditableUserAlbum: true)
            albumsByID[id] = record
            return record
        }
    }

    func addAssets(_ assetIDs: [String], toAlbumID albumID: String) async throws {
        lock.withLock {
            guard let album = albumsByID[albumID] else { return }
            var members = album.memberAssetIds
            for id in assetIDs where !members.contains(id) { members.append(id) }
            albumsByID[albumID] = PhotoEngineAlbumRecord(
                id: album.id, title: album.title, folderPath: album.folderPath,
                isEditableUserAlbum: album.isEditableUserAlbum, memberAssetIds: members
            )
        }
    }

    func removeAssets(_ assetIDs: [String], fromAlbumID albumID: String) async throws {
        lock.withLock {
            guard let album = albumsByID[albumID] else { return }
            let removeSet = Set(assetIDs)
            let members = album.memberAssetIds.filter { !removeSet.contains($0) }
            albumsByID[albumID] = PhotoEngineAlbumRecord(
                id: album.id, title: album.title, folderPath: album.folderPath,
                isEditableUserAlbum: album.isEditableUserAlbum, memberAssetIds: members
            )
        }
    }
}

private extension FixturePhotosLibraryEngine {
    static func apply(
        mutation: PhotoEngineAssetMutation,
        to current: PhotoEditableSnapshot
    ) -> PhotoEditableSnapshot {
        let loc: PhotoCoordinate? = mutation.clearLocation ? nil : (mutation.location ?? current.location)
        let cap: String? = mutation.clearCaption ? nil : (mutation.caption ?? current.caption)
        let nextRating: Int?
        if let rating = mutation.rating {
            nextRating = rating == 0 ? nil : rating
        } else {
            nextRating = current.rating
        }
        var keywords = mutation.clearKeywords ? [] : current.keywords
        keywords.removeAll { mutation.removeKeywords.contains($0) }
        for added in mutation.addKeywords where !keywords.contains(added) { keywords.append(added) }
        return PhotoEditableSnapshot(
            isFavorite: mutation.favorite ?? current.isFavorite,
            isHidden: mutation.hidden ?? current.isHidden,
            creationDate: mutation.creationDate ?? current.creationDate,
            location: loc,
            caption: cap,
            rating: nextRating,
            keywords: keywords
        )
    }

    static func normalizeUUID(_ raw: String) -> String {
        let base = raw.split(separator: "/", maxSplits: 1).first.map(String.init) ?? raw
        return base.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }
}
