import Foundation
import GrannyCore

extension PhotosService {
    public func export(_ request: PhotosExportRequest) async throws -> PhotosOutput<PhotoExportReceipt> {
        _ = request
        throw GrannyError(code: "not_implemented", message: "Photos export not yet implemented.")
    }
}
