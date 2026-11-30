import Foundation
import GrannyCore
import Photos

enum PhotosErrorTranslator {
    static func translate(_ error: Error) -> Error {
        if let granny = error as? GrannyError { return granny }
        let underlying = error as NSError
        guard underlying.domain == PHPhotosErrorDomain else { return error }
        if let access = accessError(underlying) { return access }
        switch underlying.code {
        case 3072:
            return GrannyError(code: "photos_cancelled", message: "Photos cancelled the change.",
                              exitCode: .runtimeOrUncertainFailure)
        case 3114, 3143:
            return GrannyError(code: "photos_library_unavailable", message: "The System Photo Library is unavailable.",
                              exitCode: .permissionOrGuardBlocked)
        case 3300:
            return GrannyError(code: "unsupported_change", message: "Photos does not support this change.",
                              exitCode: .permissionOrGuardBlocked)
        case 3302, 3303:
            return GrannyError(code: "invalid_resource", message: "Photos could not use the supplied resource.",
                              exitCode: .usageError)
        default:
            return GrannyError(code: "photos_write_failed", message: "PhotoKit returned error \(underlying.code).",
                              exitCode: .runtimeOrUncertainFailure)
        }
    }

    static func accessError(
        _ error: NSError, subject: String = "Photos", downloadHint: String? = nil
    ) -> GrannyError? {
        guard error.domain == PHPhotosErrorDomain else { return nil }
        switch error.code {
        case PHPhotosError.Code.networkError.rawValue:
            return GrannyError(code: "icloud_network_failed", message: "Photos could not reach iCloud.",
                              exitCode: .runtimeOrUncertainFailure, retrySafe: true)
        case PHPhotosError.Code.networkAccessRequired.rawValue:
            return downloadRequired(subject: subject, remediation: downloadHint)
        case 3310, 3311:
            return GrannyError(code: "photos_permission_required", message: "Photos Read/Write access is required.",
                              exitCode: .permissionOrGuardBlocked, missingPermission: "photos",
                              remediation: "Run granny authorize or enable Full Access in Photos privacy settings.")
        default:
            return nil
        }
    }

    static func downloadRequired(subject: String, remediation: String?) -> GrannyError {
        GrannyError(code: "icloud_download_required", message: "\(subject) requires iCloud network access.",
                   exitCode: .permissionOrGuardBlocked, remediation: remediation)
    }

    static func uncertain(_ operation: String) -> GrannyError {
        GrannyError(code: "uncertain_write", message: "Could not verify \(operation) after PhotoKit committed.",
                    exitCode: .runtimeOrUncertainFailure, retrySafe: false)
    }

    static func usage(_ message: String) -> GrannyError {
        GrannyError(code: "usage_error", message: message, exitCode: .usageError)
    }

    static func missing(_ id: String) -> GrannyError {
        GrannyError(code: "not_found", message: "\(id) was not found in the System Photo Library.", exitCode: .notFound)
    }

    static func lockedAlbum(_ id: String) -> GrannyError {
        GrannyError(code: "album_not_editable", message: "\(id) is not an editable user Album.",
                    exitCode: .permissionOrGuardBlocked)
    }

    static func lockedAsset(_ id: String) -> GrannyError {
        GrannyError(code: "asset_not_editable", message: "Photos cannot edit properties for \(id).",
                    exitCode: .permissionOrGuardBlocked)
    }
}
