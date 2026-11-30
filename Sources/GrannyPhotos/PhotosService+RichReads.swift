import Foundation
import GrannyCore

extension PhotosService {
    public func people(
        libraryPath: String? = nil,
        includeHidden: Bool = false
    ) throws -> PhotosOutput<PhotoPersonInfo> {
        _ = (libraryPath, includeHidden)
        throw GrannyError(code: "not_implemented", message: "Photos people listing not yet implemented.")
    }
}
