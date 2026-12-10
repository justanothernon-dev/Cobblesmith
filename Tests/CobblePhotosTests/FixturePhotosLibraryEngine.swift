import Foundation
import SmithCore
@testable import CobblePhotos

final class FixturePhotosLibraryEngine: PhotosLibraryEngine, @unchecked Sendable {
    private let lock = NSLock()
    var authStatus: PhotosAccessStatus
    var failSystemLibraryAvailability: Bool
    var assetsByID: [String: PhotoEngineAssetRecord]
    var resourceBytesByKey: [String: Data]
    var previewResultByID: [String: PhotoPreviewRenderResult]
    var simulatedStreamDelaySeconds: Double = 0
    var simulatedPreviewDelaySeconds: Double = 0
    var failPostCommitReadback = false
    var simulatedErrorByAssetID: [String: Error] = [:]
    var albumsByID: [String: PhotoEngineAlbumRecord]
    /// Album member Media Asset IDs keyed by Album ID (the engine DTO no longer carries membership).
    var albumMembersByID: [String: [String]]
    /// Resource IDs whose bytes live only in iCloud; streaming them needs `allowNetwork`.
    var offloadedResourceIDs: Set<String>
    /// Asset IDs whose preview render needs an iCloud download.
    var offloadedPreviewIDs: Set<String> = []
    /// Simulates another client changing a Media Asset between the PhotoKit commit and readback.
    var concurrentChange: (@Sendable (PhotoEditableSnapshot) -> PhotoEditableSnapshot)?

    private(set) var cancelledResourceRequests: [String] = []
    private(set) var cancelledPreviewRequests: [String] = []
    private(set) var createdUnitsLog: [(units: [PhotoCreationUnitInput], albumID: String?)] = []
    private(set) var appliedPatchesLog: [(localIdentifier: String, patch: PhotoEditPatch)] = []
    private(set) var applyEditCommits = 0
    private(set) var availabilityChecks = 0
    private(set) var deletedAssetIDs: [String] = []
    private var nextCreatedCounter = 1

    init(
        authStatus: PhotosAccessStatus = .granted,
        failSystemLibraryAvailability: Bool = false,
        assets: [PhotoEngineAssetRecord] = [],
        resourceBytesByKey: [String: Data] = [:],
        previewResultByID: [String: PhotoPreviewRenderResult] = [:],
        albums: [PhotoEngineAlbumRecord] = [],
        albumMembers: [String: [String]] = [:],
        offloadedResourceIDs: Set<String> = []
    ) {
        self.authStatus = authStatus
        self.failSystemLibraryAvailability = failSystemLibraryAvailability
        self.albumMembersByID = albumMembers
        self.offloadedResourceIDs = offloadedResourceIDs
        self.assetsByID = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })
        self.resourceBytesByKey = resourceBytesByKey
        self.previewResultByID = previewResultByID
        self.albumsByID = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0) })
    }

    func authorizationStatus() -> PhotosAccessStatus {
        lock.withLock { authStatus }
    }

    func verifySystemLibraryAvailable() throws {
        let shouldFail = lock.withLock {
            availabilityChecks += 1
            return failSystemLibraryAvailability
        }
        if shouldFail {
            throw SmithError(
                code: "library_identity_unverified",
                message: "The PhotoKit System Photo Library is unavailable.",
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
    ) async throws {
        let normalized = Self.normalizeUUID(assetID)
        if let injected = lock.withLock({ simulatedErrorByAssetID[normalized] }) {
            throw injected
        }
        guard let asset = lock.withLock({ assetsByID[normalized] }),
              let descriptor = asset.resources.first(where: { $0.resourceId == resourceID }) else {
            throw NSError(domain: "PHPhotosErrorDomain", code: 3303, userInfo: nil)
        }
        let offloaded = lock.withLock { offloadedResourceIDs.contains(resourceID) }
        if offloaded && !allowNetwork {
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
    }

    func renderPreviewJPEG(
        assetID: String,
        allowNetwork: Bool,
        timeoutSeconds: Double,
        maxDimension: Int?
    ) async throws -> PhotoPreviewRenderResult {
        _ = maxDimension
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
        if lock.withLock({ offloadedPreviewIDs.contains(normalized) }) && !allowNetwork {
            throw SmithError(
                code: "icloud_download_required",
                message: "Preview for \(normalized) requires iCloud download.",
                exitCode: .permissionOrGuardBlocked
            )
        }
        if let configured = lock.withLock({ previewResultByID[normalized] }) {
            return configured
        }
        return PhotoPreviewRenderResult(jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]), degraded: false)
    }

    private(set) var memberFetches: [String] = []

    /// Lightweight listing, like the live engine: membership is fetched per Album.
    func fetchAlbums() throws -> [PhotoEngineAlbumRecord] {
        lock.withLock {
            albumsByID.values.sorted { $0.id < $1.id }
        }
    }

    func fetchAlbumMembers(albumID: String) throws -> [String]? {
        lock.withLock {
            memberFetches.append(albumID)
            guard albumsByID[albumID] != nil else { return nil }
            return albumMembersByID[albumID] ?? []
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
                    )
                    if let targetAlbumID, albumsByID[targetAlbumID] != nil {
                        albumMembersByID[targetAlbumID, default: []].append(id)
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

    func applyAssetEdits(
        _ patches: [(localIdentifier: String, patch: PhotoEditPatch)]
    ) async throws -> [PhotoEngineAssetRecord] {
        try lock.withLock {
            for entry in patches {
                if let err = simulatedErrorByAssetID[Self.normalizeUUID(entry.localIdentifier)] { throw err }
            }
            appliedPatchesLog.append(contentsOf: patches)
            applyEditCommits += 1
            var updated: [PhotoEngineAssetRecord] = []
            for entry in patches {
                let id = Self.normalizeUUID(entry.localIdentifier)
                guard let current = assetsByID[id] else { continue }
                var snap = Self.apply(patch: entry.patch, to: current.snapshot)
                if let concurrentChange { snap = concurrentChange(snap) }
                let nextRecord = PhotoEngineAssetRecord(
                    id: current.id, isEdited: current.isEdited, isLivePhoto: current.isLivePhoto,
                    isRawPair: current.isRawPair, canEditProperties: current.canEditProperties,
                    snapshot: snap, resources: current.resources
                )
                assetsByID[id] = nextRecord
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
            guard albumsByID[albumID] != nil else { return }
            var members = albumMembersByID[albumID] ?? []
            for id in assetIDs where !members.contains(id) { members.append(id) }
            albumMembersByID[albumID] = members
        }
    }

    func removeAssets(_ assetIDs: [String], fromAlbumID albumID: String) async throws {
        lock.withLock {
            guard albumsByID[albumID] != nil else { return }
            let removeSet = Set(assetIDs)
            albumMembersByID[albumID] = (albumMembersByID[albumID] ?? []).filter { !removeSet.contains($0) }
        }
    }
}

private extension FixturePhotosLibraryEngine {
    static func apply(
        patch mutation: PhotoEditPatch,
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
