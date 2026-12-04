// Copyright (c) 2019-2026 Rhet Turnbull
// Copyright (c) 2026 snapsift contributors
import Darwin
import Foundation
import SmithCore
import SmithSubprocess

/// Preference, bookmark, and default-bundle discovery follow osxphotos (MIT) and SnapSift (MIT).
struct PhotosLibraryDiscovery {
    let config: PhotosDiscoveryConfig
    /// Runs the Spotlight search; the live runner unless a caller supplies its own.
    var subprocessRunner: any SubprocessRunner = LiveSubprocessRunner()

    var systemLibrary: URL? {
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

    func discover(searchRoots: [String], library: URL? = nil) throws -> [PhotoLibraryInfo] {
        let system = systemLibrary
        var sources: [String: Set<String>] = [:]
        func add(_ url: URL?, from source: String) {
            guard let url, url.isFileURL, url.pathExtension.lowercased() == "photoslibrary" else { return }
            sources[PhotosLibraryIdentityBridge.canonical(url).path, default: []].insert(source)
        }
        add(library, from: "explicit")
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
        let invocation = SubprocessInvocation(
            executablePath: "/usr/bin/mdfind",
            arguments: ["-0", "kMDItemFSName == '*.photoslibrary'cd"],
            timeout: .seconds(5)
        )
        let runner = subprocessRunner
        let result: SubprocessResult
        do {
            result = try DispatchQueue(label: "cobble.photos.spotlight").sync {
                try runner.runSynchronously(invocation)
            }
        } catch SubprocessFailure.timedOut {
            throw SmithError(code: "spotlight_unavailable", message: "Spotlight search timed out.",
                             exitCode: .runtimeOrUncertainFailure)
        } catch {
            throw SmithError(code: "spotlight_unavailable", message: "Spotlight could not search for Photo Libraries.",
                             exitCode: .runtimeOrUncertainFailure)
        }
        guard result.exitCode == 0 else {
            throw SmithError(code: "spotlight_unavailable", message: "Spotlight could not search for Photo Libraries.",
                             exitCode: .runtimeOrUncertainFailure)
        }
        return result.stdout.split(separator: 0, omittingEmptySubsequences: true)
            .compactMap { String(bytes: $0, encoding: .utf8) }
    }
}
