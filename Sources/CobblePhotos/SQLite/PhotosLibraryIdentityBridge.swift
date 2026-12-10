import Foundation

enum PhotosLibraryIdentityBridge {
    /// Canonical bundle paths distinguish a library from a backup containing the same database UUIDs.
    static func canonical(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// Preserve receipt order, preferring a caller's full identifier when its bare UUID also appears.
    static func preferredAssetIDs(_ ids: [String]) -> [String] {
        var result: [String] = []
        var positions: [String: Int] = [:]
        for id in ids {
            let uuid = assetUUID(id)
            if let index = positions[uuid] {
                if id.contains("/"), !result[index].contains("/") { result[index] = id }
            } else {
                positions[uuid] = result.count
                result.append(id)
            }
        }
        return result
    }

    static func assetUUID(_ identifier: String) -> String {
        let uuid = identifier.prefix { $0 != "/" }
        return uuid.uppercased()
    }
}
