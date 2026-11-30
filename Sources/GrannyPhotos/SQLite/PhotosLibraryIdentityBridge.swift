import Foundation

enum PhotosLibraryIdentityBridge {
    /// Canonical bundle paths distinguish a library from a backup containing the same database UUIDs.
    static func canonical(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    static func assetUUID(_ identifier: String) -> String {
        let uuid = identifier.range(of: "/L0/").map { identifier[..<$0.lowerBound] } ?? identifier[...]
        return uuid.uppercased()
    }
}
