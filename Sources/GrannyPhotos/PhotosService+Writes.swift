import Foundation
import GrannyCore

extension PhotosService {
    public func importAssets(_ request: PhotosImportRequest) async throws -> PhotosOutput<PhotoImportReceipt> {
        _ = request
        throw GrannyError(code: "not_implemented", message: "Photos import not yet implemented.")
    }

    public func editAssets(_ request: PhotosEditRequest) async throws -> PhotosOutput<PhotoEditReceipt> {
        _ = request
        throw GrannyError(code: "not_implemented", message: "Photos edit not yet implemented.")
    }

    public func createAlbum(
        title: String,
        dryRun: Bool = false,
        libraryPath: String? = nil
    ) async throws -> PhotosOutput<PhotoAlbumWriteReceipt> {
        _ = (title, dryRun, libraryPath)
        throw GrannyError(code: "not_implemented", message: "Photos album create not yet implemented.")
    }

    public func addAlbumMembers(
        album: String,
        assetIDs: [String],
        dryRun: Bool = false,
        libraryPath: String? = nil
    ) async throws -> PhotosOutput<PhotoAlbumWriteReceipt> {
        _ = (album, assetIDs, dryRun, libraryPath)
        throw GrannyError(code: "not_implemented", message: "Photos album add not yet implemented.")
    }

    public func removeAlbumMembers(
        album: String,
        assetIDs: [String],
        dryRun: Bool = false,
        libraryPath: String? = nil
    ) async throws -> PhotosOutput<PhotoAlbumWriteReceipt> {
        _ = (album, assetIDs, dryRun, libraryPath)
        throw GrannyError(code: "not_implemented", message: "Photos album remove not yet implemented.")
    }
}
