import Photos

enum PhotoKitAssetLookup {
    static func fetchOptions(prefetchMetadata: Bool = false) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAllBurstAssets = true
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        #if compiler(>=6.4)
        if #available(macOS 27, *) { options.prefetchAssetExtendedMetadata = prefetchMetadata }
        #endif
        return options
    }

    static func find(_ ids: [String], prefetchMetadata: Bool = false) -> [PHAsset?] {
        let localIDs = ids.map(localIdentifier)
        let options = fetchOptions(prefetchMetadata: prefetchMetadata)
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: localIDs, options: options)
        var indexed: [String: PHAsset] = [:]
        for index in 0..<assets.count {
            let asset = assets.object(at: index)
            indexed[asset.localIdentifier] = asset
        }
        return localIDs.map { indexed[$0] }
    }

    static func require(_ ids: [String]) throws -> [PHAsset] {
        try zip(ids, find(ids)).map { id, asset in
            guard let asset else { throw PhotosErrorTranslator.missing(id) }
            return asset
        }
    }

    static func localIdentifier(_ id: String) -> String {
        id.contains("/") ? id : "\(PhotosLibraryIdentityBridge.assetUUID(id))/L0/001"
    }
}
