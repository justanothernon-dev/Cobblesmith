// Copyright (c) 2019-2026 Rhet Turnbull
// Copyright (c) 2026 snapsift contributors
import Foundation
import SmithCore

/// Preference, bookmark, and default-bundle discovery follow osxphotos (MIT) and SnapSift (MIT).
struct PhotosLibraryDiscovery {
    let config: PhotosDiscoveryConfig

    var systemLibrary: URL? {
        if let override = config.systemLibraryURL {
            return PhotosLibraryIdentityBridge.canonical(override)
        }
        for url in [config.photolibrarydGroupPlistURL, config.photolibrarydContainerPlistURL] {
            if let path = preference("SystemLibraryPath", at: url) as? String, path.hasPrefix("/") {
                return PhotosLibraryIdentityBridge.canonical(URL(fileURLWithPath: path))
            }
        }
        let conventional = config.homeDirectory.appendingPathComponent("Pictures/Photos Library.photoslibrary")
        let candidates = [lastOpened, conventional].compactMap { $0 }.filter {
            FileManager.default.fileExists(atPath: $0.path)
        }.map(PhotosLibraryIdentityBridge.canonical)
        guard let first = candidates.first, candidates.allSatisfy({ $0.path == first.path }) else { return nil }
        return first
    }

    private var lastOpened: URL? {
        guard let data = preference("IPXDefaultLibraryURLBookmark", at: config.photosAppPlistURL) as? Data else {
            return nil
        }
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                        relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    private func preference(_ key: String, at url: URL) -> Any? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return plist[key]
    }
}
