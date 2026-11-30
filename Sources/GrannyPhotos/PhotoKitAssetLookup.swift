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

    static func find(
        _ ids: [String],
        prefetchMetadata: Bool = false,
        options customOptions: PHFetchOptions? = nil
    ) -> [PHAsset?] {
        let localIDs = ids.map(localIdentifier)
        let options = customOptions ?? fetchOptions(prefetchMetadata: prefetchMetadata)
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: localIDs, options: options)
        var indexed: [String: PHAsset] = [:]
        for index in 0..<assets.count {
            let asset = assets.object(at: index)
            indexed[asset.localIdentifier] = asset
        }
        var missing = Set(zip(ids, localIDs).compactMap { id, localID in
            !id.contains("/") && indexed[localID] == nil ? PhotosLibraryIdentityBridge.assetUUID(id) : nil
        })
        if !missing.isEmpty {
            let all = PHAsset.fetchAssets(with: options)
            for index in 0..<all.count {
                let asset = all.object(at: index)
                let uuid = PhotosLibraryIdentityBridge.assetUUID(asset.localIdentifier)
                if missing.remove(uuid) != nil { indexed[uuid] = asset }
                if missing.isEmpty { break }
            }
        }
        return zip(ids, localIDs).map { id, localID in
            indexed[localID] ?? (id.contains("/") ? nil : indexed[PhotosLibraryIdentityBridge.assetUUID(id)])
        }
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
