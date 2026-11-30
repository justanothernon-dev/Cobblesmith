import Foundation
import GrannyCore
import os
import Photos

enum PhotoKitWriteDriver {
    static func fetchOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAllBurstAssets = true
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        #if compiler(>=6.4)
        if #available(macOS 27, *) { options.prefetchAssetExtendedMetadata = true }
        #endif
        return options
    }

    static func fetchAssets(_ ids: [String]) throws -> [PHAsset] {
        let localIDs = ids.map { $0.contains("/L0/") ? $0 : "\(PhotosLibraryIdentityBridge.assetUUID($0))/L0/001" }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: localIDs, options: fetchOptions())
        var indexed: [String: PHAsset] = [:]
        for index in 0..<assets.count {
            let asset = assets.object(at: index)
            indexed[asset.localIdentifier] = asset
        }
        return try localIDs.map {
            guard let asset = indexed[$0] else { throw PhotosErrorTranslator.missing($0) }
            return asset
        }
    }

    /// PhotoKit runs the change block on its own queue. Publish placeholder IDs only after commit.
    /// A block can reject preflight before staging its first change.
    static func changes<Value: Sendable>(
        _ stage: @escaping @Sendable () throws(GrannyError) -> Value
    ) async throws -> Value {
        let result = OSAllocatedUnfairLock(initialState: Optional<Result<Value, GrannyError>>.none)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let staged = Result(catching: stage)
                result.withLock { $0 = staged }
            }
        } catch {
            throw PhotosErrorTranslator.translate(error)
        }
        guard let staged = result.withLock({ $0 }) else {
            throw PhotosErrorTranslator.uncertain("the PhotoKit transaction")
        }
        return try staged.get()
    }
}
