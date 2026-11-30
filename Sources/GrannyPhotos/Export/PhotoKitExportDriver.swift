import Foundation
import GrannyCore

enum PhotoKitExportDriver {
    static func streamResource(
        assetID: String,
        resourceID: String,
        destinationURL: URL,
        allowNetwork: Bool,
        timeoutSeconds: Double
    ) async throws -> Bool {
        _ = (assetID, resourceID, destinationURL, allowNetwork, timeoutSeconds)
        throw GrannyError(code: "not_implemented", message: "PhotoKit resource export not yet implemented.")
    }

    static func renderPreviewJPEG(
        assetID: String,
        allowNetwork: Bool,
        timeoutSeconds: Double
    ) async throws -> PhotoPreviewRenderResult {
        _ = (assetID, allowNetwork, timeoutSeconds)
        throw GrannyError(code: "not_implemented", message: "PhotoKit preview export not yet implemented.")
    }
}
