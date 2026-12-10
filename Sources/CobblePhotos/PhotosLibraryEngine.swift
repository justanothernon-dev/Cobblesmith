import Foundation
import SmithCore

/// Resource stream descriptor surfaced by `PhotosLibraryEngine` for `export`.
public struct PhotoEngineResourceDescriptor: Sendable, Equatable {
    public let resourceId: String
    public let role: String
    public let filename: String

    public init(resourceId: String, role: String, filename: String) {
        self.resourceId = resourceId
        self.role = role
        self.filename = filename
    }
}

/// Asset record surfaced by `PhotosLibraryEngine` for `export`, `edit`, and `album`.
public struct PhotoEngineAssetRecord: Sendable, Equatable {
    public let id: String
    var localIdentifier: String
    public let isEdited: Bool
    public let isLivePhoto: Bool
    public let isRawPair: Bool
    public let canEditProperties: Bool
    public let snapshot: PhotoEditableSnapshot
    public let resources: [PhotoEngineResourceDescriptor]

    public init(
        id: String,
        isEdited: Bool = false,
        isLivePhoto: Bool = false,
        isRawPair: Bool = false,
        canEditProperties: Bool = true,
        snapshot: PhotoEditableSnapshot = .empty,
        resources: [PhotoEngineResourceDescriptor] = []
    ) {
        self.id = id
        self.localIdentifier = id
        self.isEdited = isEdited
        self.isLivePhoto = isLivePhoto
        self.isRawPair = isRawPair
        self.canEditProperties = canEditProperties
        self.snapshot = snapshot
        self.resources = resources
    }
}

/// Album record surfaced by `PhotosLibraryEngine` for `import --album` and `album`.
/// `fetchAlbums()` returns lightweight records; read one Album's members with `fetchAlbumMembers(albumID:)`.
public struct PhotoEngineAlbumRecord: Sendable, Equatable {
    public let id: String
    let localIdentifier: String
    public let title: String
    public let folderPath: String?
    public let isEditableUserAlbum: Bool

    public init(
        id: String,
        title: String,
        folderPath: String? = nil,
        isEditableUserAlbum: Bool = true,
        localIdentifier: String? = nil
    ) {
        self.id = id
        self.localIdentifier = localIdentifier ?? id
        self.title = title
        self.folderPath = folderPath
        self.isEditableUserAlbum = isEditableUserAlbum
    }
}

/// Logical resource file staged for `PHAssetCreationRequest` during `import`.
public struct PhotoCreationResourceInput: Sendable, Equatable {
    public let role: String
    public let fileURL: URL
    public let originalFilename: String

    public init(role: String, fileURL: URL, originalFilename: String) {
        self.role = role
        self.fileURL = fileURL
        self.originalFilename = originalFilename
    }
}

/// Logical capture unit passed into `PhotosLibraryEngine.createAssets`.
public struct PhotoCreationUnitInput: Sendable, Equatable {
    public let unitKind: String
    public let resources: [PhotoCreationResourceInput]

    public init(unitKind: String, resources: [PhotoCreationResourceInput]) {
        self.unitKind = unitKind
        self.resources = resources
    }
}

/// Preview JPEG result returned by `PhotosLibraryEngine.renderPreviewJPEG`.
public struct PhotoPreviewRenderResult: Sendable, Equatable {
    public let jpegData: Data
    public let degraded: Bool

    public init(jpegData: Data, degraded: Bool) {
        self.jpegData = jpegData
        self.degraded = degraded
    }
}

/// Seam abstracting System-Library PhotoKit exports, imports, metadata edits, and user Album changes.
public protocol PhotosLibraryEngine: Sendable {
    func authorizationStatus() -> PhotosAccessStatus
    func verifySystemLibraryAvailable() throws
    func fetchAssets(ids: [String]) throws -> [PhotoEngineAssetRecord]
    func streamResource(
        assetID: String,
        resourceID: String,
        destinationURL: URL,
        allowNetwork: Bool,
        timeoutSeconds: Double
    ) async throws
    /// A preview whose longest edge is at most `maxDimension` pixels; `nil` keeps the default bound.
    func renderPreviewJPEG(
        assetID: String,
        allowNetwork: Bool,
        timeoutSeconds: Double,
        maxDimension: Int?
    ) async throws -> PhotoPreviewRenderResult
    func fetchAlbums() throws -> [PhotoEngineAlbumRecord]
    /// Member Media Asset IDs of one Album, including hidden and burst members, or `nil` when it is gone.
    func fetchAlbumMembers(albumID: String) throws -> [String]?
    func createAssets(
        units: [PhotoCreationUnitInput],
        targetAlbumID: String?
    ) async throws -> [String]
    func applyAssetEdits(
        _ patches: [(localIdentifier: String, patch: PhotoEditPatch)]
    ) async throws -> [PhotoEngineAssetRecord]
    func createUserAlbum(title: String) async throws -> PhotoEngineAlbumRecord
    func addAssets(_ assetIDs: [String], toAlbumID albumID: String) async throws
    func removeAssets(_ assetIDs: [String], fromAlbumID albumID: String) async throws
}
