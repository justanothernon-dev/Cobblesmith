import Foundation
import GrannyCore

enum PhotoKitWriteDriver {
    static func fetchAlbums() throws -> [PhotoEngineAlbumRecord] {
        throw GrannyError(code: "not_implemented", message: "PhotoKit album fetch not yet implemented.")
    }

    static func createAssets(units: [PhotoCreationUnitInput], targetAlbumID: String?) async throws -> [String] {
        _ = (units, targetAlbumID)
        throw GrannyError(code: "not_implemented", message: "PhotoKit import creation not yet implemented.")
    }

    static func applyAssetEdits(
        _ mutations: [PhotoEngineAssetMutation],
        refetch: @Sendable ([String]) throws -> [PhotoEngineAssetRecord]
    ) async throws -> [PhotoEngineAssetRecord] {
        _ = (mutations, refetch)
        throw GrannyError(code: "not_implemented", message: "PhotoKit asset mutation not yet implemented.")
    }

    static func createUserAlbum(title: String) async throws -> PhotoEngineAlbumRecord {
        _ = title
        throw GrannyError(code: "not_implemented", message: "PhotoKit album creation not yet implemented.")
    }

    static func addAssets(_ assetIDs: [String], toAlbumID albumID: String) async throws {
        _ = (assetIDs, albumID)
        throw GrannyError(code: "not_implemented", message: "PhotoKit album add not yet implemented.")
    }

    static func removeAssets(_ assetIDs: [String], fromAlbumID albumID: String) async throws {
        _ = (assetIDs, albumID)
        throw GrannyError(code: "not_implemented", message: "PhotoKit album remove not yet implemented.")
    }
}
