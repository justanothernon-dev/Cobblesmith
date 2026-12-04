// Copyright (c) 2026 snapsift contributors
// Copyright (c) 2026 Chris Hall
import Foundation
import SmithCore
import Photos

// Album placeholder readback and membership diffs adapted from swift-photos-automation and Snapsift (MIT).
extension PhotoKitWriteDriver {
    static func fetchAlbums() throws -> [PhotoEngineAlbumRecord] {
        let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        return (0..<collections.count).map { albumRecord(collections.object(at: $0)) }
    }

    /// Members of the one Album with this local identifier, including hidden and burst Media Assets.
    static func fetchAlbumMembers(localIdentifier: String) -> [String]? {
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [localIdentifier],
                                                                  options: nil).firstObject else { return nil }
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAllBurstAssets = true
        let members = PHAsset.fetchAssets(in: album, options: options)
        return (0..<members.count).map {
            PhotosLibraryIdentityBridge.assetUUID(members.object(at: $0).localIdentifier)
        }
    }

    /// Identity, title, folder path and editability only: membership is fetched per Album.
    private static func albumRecord(_ album: PHAssetCollection) -> PhotoEngineAlbumRecord {
        var path: [String] = []
        var child: PHCollection = album
        while let folder = PHCollectionList.fetchCollectionListsContaining(child, options: nil).firstObject,
              folder.collectionListSubtype == .regularFolder, let title = folder.localizedTitle {
            path.append(title)
            child = folder
        }
        return PhotoEngineAlbumRecord(id: PhotosLibraryIdentityBridge.assetUUID(album.localIdentifier),
                                      title: album.localizedTitle ?? "",
                                      folderPath: path.isEmpty ? nil : path.reversed().joined(separator: "/"),
                                      isEditableUserAlbum: album.assetCollectionSubtype == .albumRegular
                                        && album.canPerform(.addContent) && album.canPerform(.removeContent),
                                      localIdentifier: album.localIdentifier)
    }

    static func collection(_ id: String, operation: PHCollectionEditOperation) throws -> PHAssetCollection {
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
        else { throw PhotosErrorTranslator.missing(id) }
        guard album.assetCollectionSubtype == .albumRegular, album.canPerform(operation) else {
            throw PhotosErrorTranslator.lockedAlbum(id)
        }
        return album
    }

    static func createUserAlbum(title: String) async throws -> PhotoEngineAlbumRecord {
        let id = try await changes {
            PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                .placeholderForCreatedAssetCollection.localIdentifier
        }
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject,
              album.localizedTitle == title else { throw PhotosErrorTranslator.uncertain("the new Album") }
        return albumRecord(album)
    }

    static func addAssets(_ assetIDs: [String], toAlbumID albumID: String) async throws {
        try await changeMembers(assetIDs, albumID: albumID, adding: true)
    }

    static func removeAssets(_ assetIDs: [String], fromAlbumID albumID: String) async throws {
        try await changeMembers(assetIDs, albumID: albumID, adding: false)
    }

    private static func changeMembers(_ ids: [String], albumID: String, adding: Bool) async throws {
        let album = try collection(albumID, operation: adding ? .addContent : .removeContent)
        let assets = try PhotoKitAssetLookup.require(ids)
        try await changes { () throws(SmithError) in
            guard let change = PHAssetCollectionChangeRequest(for: album) else {
                throw PhotosErrorTranslator.lockedAlbum(albumID)
            }
            if adding {
                change.addAssets(assets as NSArray)
            } else {
                change.removeAssets(assets as NSArray)
            }
        }
    }
}
