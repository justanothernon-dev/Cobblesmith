import Darwin
import Foundation
import GrannyCore

/// Preference, bookmark, and default-bundle discovery follow osxphotos (MIT) and SnapSift (MIT).
struct PhotosLibraryDiscovery {
    let config: PhotosDiscoveryConfig

    /// Resolves the System Photo Library across macOS 26 and 27:
    /// 1. `SystemLibraryPath` in photolibraryd's group (macOS 27+) or container plist when present.
    /// 2. Photos.app's `IPXDefaultLibraryURLBookmark` (macOS 26 dropped photolibraryd's `SystemLibraryPath`),
    ///    provided the resolved bundle exists on disk (PhotoKit callers still verify UUID identity).
    /// 3. Conventional `~/Pictures/Photos Library.photoslibrary` when present on disk.
    var systemLibrary: URL? {
        for url in [config.photolibrarydGroupPlistURL, config.photolibrarydContainerPlistURL] {
            if let path = preference("SystemLibraryPath", at: url) as? String, path.hasPrefix("/") {
                return PhotosLibraryIdentityBridge.canonical(URL(fileURLWithPath: path))
            }
        }
        if let lastOpened, FileManager.default.fileExists(atPath: lastOpened.path) {
            return PhotosLibraryIdentityBridge.canonical(lastOpened)
        }
        let conventional = config.homeDirectory.appendingPathComponent("Pictures/Photos Library.photoslibrary")
        if FileManager.default.fileExists(atPath: conventional.path) {
            return PhotosLibraryIdentityBridge.canonical(conventional)
        }
        return nil
    }

    private var lastOpened: URL? {
        guard let data = preference("IPXDefaultLibraryURLBookmark", at: config.photosAppPlistURL) as? Data else {
            return nil
        }
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                        relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    func discover(searchRoots: [String]) throws -> [PhotoLibraryInfo] {
        let system = systemLibrary
        var sources: [String: Set<String>] = [:]
        func add(_ url: URL?, from source: String) {
            guard let url, url.isFileURL, url.pathExtension.lowercased() == "photoslibrary" else { return }
            sources[PhotosLibraryIdentityBridge.canonical(url).path, default: []].insert(source)
        }
        add(system, from: "system")
        add(lastOpened, from: "bookmark")
        let pictures = config.homeDirectory.appendingPathComponent("Pictures")
        for url in (try? FileManager.default.contentsOfDirectory(at: pictures, includingPropertiesForKeys: nil)) ?? [] {
            add(url, from: "pictures")
        }
        for root in searchRoots {
            let rootURL = URL(fileURLWithPath: root)
            if rootURL.pathExtension.lowercased() == "photoslibrary" {
                add(rootURL, from: "searchRoot")
                continue
            }
            let entries = FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: nil,
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let url = entries?.nextObject() as? URL {
                if url.pathExtension.lowercased() == "photoslibrary" {
                    entries?.skipDescendants()
                    add(url, from: "searchRoot")
                }
            }
        }
        let spotlight = try config.spotlightLibraryPaths ?? (sources.isEmpty ? spotlightPaths() : [])
        for path in spotlight { add(URL(fileURLWithPath: path), from: "spotlight") }
        return sources.keys.sorted().map { path in
            let url = URL(fileURLWithPath: path)
            // Preserve inaccessible candidates so opening the database can report Full Disk Access accurately.
            let missing = access(path, F_OK) != 0 && (errno == ENOENT || errno == ENOTDIR)
            let model = missing ? nil : try? PhotosSQLiteStore.read(library: url, PhotosSchemaResolver.modelVersion)
            return PhotoLibraryInfo(path: path, name: url.deletingPathExtension().lastPathComponent,
                                    isSystemLibrary: path == system?.path, exists: !missing, modelVersion: model,
                                    sources: sources[path, default: []].sorted())
        }
    }

    private func preference(_ key: String, at url: URL) -> Any? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return plist[key]
    }

    private func spotlightPaths() throws -> [String] {
        let process = Process()
        // A temporary, unlinked stream lets mdfind finish even when its results exceed pipe capacity.
        guard let output = tmpfile() else { throw POSIXError(.EIO) }
        defer { fclose(output) }
        let handle = FileHandle(fileDescriptor: fileno(output), closeOnDealloc: false)
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = ["-0", "kMDItemFSName == '*.photoslibrary'cd"]
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        try process.run()
        guard finished.wait(timeout: .now() + 5) == .success else {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            throw GrannyError(code: "spotlight_unavailable", message: "Spotlight search timed out.",
                              exitCode: .runtimeOrUncertainFailure)
        }
        guard process.terminationStatus == 0 else {
            throw GrannyError(code: "spotlight_unavailable", message: "Spotlight could not search for Photo Libraries.",
                              exitCode: .runtimeOrUncertainFailure)
        }
        try handle.seek(toOffset: 0)
        let data = try handle.readToEnd() ?? Data()
        return data.split(separator: 0).compactMap { String(bytes: $0, encoding: .utf8) }
    }
}
