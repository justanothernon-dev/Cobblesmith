import Foundation
import SmithCore

/// Resource stream descriptor surfaced by `PhotosLibraryEngine` for `export`.
public struct PhotoEngineResourceDescriptor: Sendable, Equatable {
    public let resourceId: String
    public let role: String
    public let filename: String
    public let uti: String
    public let isLocallyAvailable: Bool

    public init(
        resourceId: String,
        role: String,
        filename: String,
        uti: String,
        isLocallyAvailable: Bool = true
    ) {
        self.resourceId = resourceId
        self.role = role
        self.filename = filename
        self.uti = uti
        self.isLocallyAvailable = isLocallyAvailable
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
    public let isCloudShared: Bool
    public let snapshot: PhotoEditableSnapshot
    public let resources: [PhotoEngineResourceDescriptor]

    public init(
        id: String,
        isEdited: Bool = false,
        isLivePhoto: Bool = false,
        isRawPair: Bool = false,
        canEditProperties: Bool = true,
        isCloudShared: Bool = false,
        snapshot: PhotoEditableSnapshot = PhotoEditableSnapshot(),
        resources: [PhotoEngineResourceDescriptor] = []
    ) {
        self.id = id
        self.localIdentifier = id
        self.isEdited = isEdited
        self.isLivePhoto = isLivePhoto
        self.isRawPair = isRawPair
        self.canEditProperties = canEditProperties
        self.isCloudShared = isCloudShared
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
    public let memberAssetIds: [String]

    public init(
        id: String,
        title: String,
        folderPath: String? = nil,
        isEditableUserAlbum: Bool = true,
        memberAssetIds: [String] = [],
        localIdentifier: String? = nil
    ) {
        self.id = id
        self.localIdentifier = localIdentifier ?? id
        self.title = title
        self.folderPath = folderPath
        self.isEditableUserAlbum = isEditableUserAlbum
        self.memberAssetIds = memberAssetIds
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
    public let creationDate: Date?
    public let location: PhotoCoordinate?

    public init(
        unitKind: String,
        resources: [PhotoCreationResourceInput],
        creationDate: Date? = nil,
        location: PhotoCoordinate? = nil
    ) {
        self.unitKind = unitKind
        self.resources = resources
        self.creationDate = creationDate
        self.location = location
    }
}

/// Preview JPEG result returned by `PhotosLibraryEngine.renderPreviewJPEG`.
public struct PhotoPreviewRenderResult: Sendable, Equatable {
    public let jpegData: Data
    public let degraded: Bool
    public let downloadedFromCloud: Bool

    public init(jpegData: Data, degraded: Bool, downloadedFromCloud: Bool = false) {
        self.jpegData = jpegData
        self.degraded = degraded
        self.downloadedFromCloud = downloadedFromCloud
    }
}

/// Mutation payload applied to one asset inside `PhotosLibraryEngine.applyAssetEdits`.
public struct PhotoEngineAssetMutation: Sendable, Equatable {
    public let id: String
    public let favorite: Bool?
    public let hidden: Bool?
    public let creationDate: Date?
    public let location: PhotoCoordinate?
    public let clearLocation: Bool
    public let caption: String?
    public let clearCaption: Bool
    public let rating: Int?
    public let addKeywords: [String]
    public let removeKeywords: [String]
    public let clearKeywords: Bool

    public init(
        id: String,
        favorite: Bool? = nil,
        hidden: Bool? = nil,
        creationDate: Date? = nil,
        location: PhotoCoordinate? = nil,
        clearLocation: Bool = false,
        caption: String? = nil,
        clearCaption: Bool = false,
        rating: Int? = nil,
        addKeywords: [String] = [],
        removeKeywords: [String] = [],
        clearKeywords: Bool = false
    ) {
        self.id = id
        self.favorite = favorite
        self.hidden = hidden
        self.creationDate = creationDate
        self.location = location
        self.clearLocation = clearLocation
        self.caption = caption
        self.clearCaption = clearCaption
        self.rating = rating
        self.addKeywords = addKeywords
        self.removeKeywords = removeKeywords
        self.clearKeywords = clearKeywords
    }
}

/// Seam abstracting System-Library PhotoKit exports, imports, metadata edits, and user Album changes.
public protocol PhotosLibraryEngine: Sendable {
    func authorizationStatus() -> PhotosAccessStatus
    func verifySystemLibraryBridge(systemLibraryURL: URL, sampledSQLiteAssetIDs: [String]) throws
    func fetchAssets(ids: [String]) throws -> [PhotoEngineAssetRecord]
    func streamResource(
        assetID: String,
        resourceID: String,
        destinationURL: URL,
        allowNetwork: Bool,
        timeoutSeconds: Double
    ) async throws -> Bool
    func renderPreviewJPEG(
        assetID: String,
        allowNetwork: Bool,
        timeoutSeconds: Double
    ) async throws -> PhotoPreviewRenderResult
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
    func applyAssetEdits(_ mutations: [PhotoEngineAssetMutation]) async throws -> [PhotoEngineAssetRecord]
    func createUserAlbum(title: String) async throws -> PhotoEngineAlbumRecord
    func addAssets(_ assetIDs: [String], toAlbumID albumID: String) async throws
    func removeAssets(_ assetIDs: [String], fromAlbumID albumID: String) async throws
}

public extension PhotosLibraryEngine {
    /// Engines without their own bound render the default preview.
    func renderPreviewJPEG(
        assetID: String,
        allowNetwork: Bool,
        timeoutSeconds: Double,
        maxDimension: Int?
    ) async throws -> PhotoPreviewRenderResult {
        try await renderPreviewJPEG(assetID: assetID, allowNetwork: allowNetwork, timeoutSeconds: timeoutSeconds)
    }

    func fetchAlbumMembers(albumID: String) throws -> [String]? {
        try fetchAlbums().first { $0.localIdentifier == albumID }?.memberAssetIds
    }
}
