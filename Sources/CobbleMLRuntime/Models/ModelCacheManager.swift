import Darwin
import Foundation
import os
import SmithCore
import SmithMLContract

/// Owns the Core ML model cache at `~/Library/Caches/Cobblesmith/models/<repo-slug>/<commit-sha>/`: it
/// downloads pinned files, checks their SHA-256, compiles each source package once, and removes revisions no
/// build uses any more. Audio models stay in FluidAudio's own cache and are warmed through `externalWarmer`.
public struct ModelCacheManager: Sendable {
    public typealias Downloader = @Sendable (_ url: URL) async throws -> Data
    public typealias Compiler = @Sendable (_ mlpackageURL: URL, _ destinationDirectory: URL) async throws -> URL
    public typealias Verifier = @Sendable (_ compiledModelURL: URL) async throws -> Void
    public typealias ExternalWarmer = @Sendable (_ family: ModelFamily, _ offline: Bool) async throws -> Void

    public let cacheRoot: URL
    public let ttsCompiled: Bool
    let bundles: [ModelBundleDescriptor]
    let downloader: Downloader?
    let compiler: Compiler?
    let verifier: Verifier?
    let externalWarmer: ExternalWarmer?

    /// Every argument has a live default: the user's cache directory, the pinned `ModelManifest`, a
    /// `URLSession` download, and Core ML's own compiler and loader.
    public init(
        cacheRoot: URL? = nil,
        bundles: [ModelBundleDescriptor]? = nil,
        ttsCompiled: Bool = false,
        downloader: Downloader? = nil,
        compiler: Compiler? = nil,
        verifier: Verifier? = nil,
        externalWarmer: ExternalWarmer? = nil
    ) {
        self.cacheRoot = cacheRoot ?? SmithPaths.homeDirectoryURL()
            .appendingPathComponent("Library/Caches/Cobblesmith/models", isDirectory: true)
        self.bundles = bundles ?? ModelManifest.allBundles
        self.ttsCompiled = ttsCompiled
        self.downloader = downloader
        self.compiler = compiler
        self.verifier = verifier
        self.externalWarmer = externalWarmer
    }

    /// The families a plain `warm` prepares. The larger photo-scoring and classification models stay
    /// opt-in so a default run never surprises anyone's disk.
    public static func defaultFamilies(ttsCompiled: Bool) -> [ModelFamily] {
        ttsCompiled ? [.embeddings, .asr, .tts] : [.embeddings, .asr]
    }

    /// Makes every requested family ready to run: downloads what is missing, checks each file against its
    /// pinned SHA-256, compiles source packages, verifies the compiled models, and only then removes the
    /// sources. With `offline` nothing is downloaded and a missing model fails with `model_not_cached`.
    public func warm(families: [ModelFamily]? = nil, offline: Bool = false) async throws -> ModelWarmReceipt {
        var requested: [ModelFamily] = []
        for family in families ?? Self.defaultFamilies(ttsCompiled: ttsCompiled) where !requested.contains(family) {
            requested.append(family)
        }
        if requested.contains(.tts), !ttsCompiled {
            throw SmithError(
                code: "capability_not_built",
                message: "This cobble-ml was built without text-to-speech, so it has no tts models to warm.",
                exitCode: .usageError,
                remediation: "Rebuild with: \(MLRuntimePaths.buildCommand) --traits MLAudioTTS"
            )
        }
        var compiledBundles: [String] = []
        for family in requested {
            switch family {
            case .asr, .tts:
                try await warmExternally(family, offline: offline)
            case .embeddings, .siglip2, .d3Mini, .embeddingsMedia:
                // Media tokens are embedded by the text model, so the media family warms it too.
                for bundle in bundles where bundle.family == family
                    || (family == .embeddingsMedia && bundle.family == .embeddings) {
                    guard !compiledBundles.contains(bundle.id) else { continue }
                    _ = try await prepare(bundle, offline: offline, recheck: true)
                    compiledBundles.append(bundle.id)
                }
            }
        }
        return ModelWarmReceipt(
            warmedFamilies: requested, compiledBundles: compiledBundles, cacheRoot: cacheRoot.path
        )
    }

    /// The directory holding one model's compiled files, preparing it first when anything is missing. A model
    /// that is already compiled and verified is returned without being loaded again.
    public func modelDirectory(for bundle: ModelBundleDescriptor, offline: Bool = false) async throws -> URL {
        try await prepare(bundle, offline: offline, recheck: false)
    }

    /// Prepares only a multi-bucket model's shared loose files (`tokenizer.json`, tables, config) so individual
    /// size buckets can be downloaded and compiled lazily on first demand via `preparePackage(_:of:offline:)`.
    public func prepareLooseAssets(for bundle: ModelBundleDescriptor, offline: Bool = false) async throws -> URL {
        try await prepareLoose(bundle, offline: offline)
    }

    /// Prepares one `.mlpackage` bucket of a multi-package model bundle on demand.
    public func preparePackage(
        _ packageName: String, of bundle: ModelBundleDescriptor, offline: Bool = false
    ) async throws {
        try await prepareSinglePackage(packageName, of: bundle, offline: offline)
    }

    /// IDs of the Core ML models that are compiled, verified, and complete on disk. Reads file presence only.
    public func cachedModelIDs() -> [String] {
        bundles.filter(isReady).map(\.id).sorted()
    }

    /// Removes every `<repo-slug>/<commit-sha>/` directory that neither this manager's models nor the pinned
    /// `ModelManifest` uses, and reports what it removed.
    public func prune() async throws -> ModelPruneReceipt {
        let candidates = Self.subdirectories(of: cacheRoot)
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .flatMap { repository in
            Self.subdirectories(of: repository).filter { revision in
                let slug = repository.lastPathComponent
                let commit = revision.lastPathComponent
                return !bundles.contains { $0.repoSlug == slug && $0.revision == commit }
                    && !ModelManifest.isReferenced(repoSlug: slug, revision: commit)
            }
        }
        // Lock every candidate before deleting any so contention leaves the cache intact.
        var locks: [Int32] = []
        defer { for lock in locks { close(lock) } }
        for revision in candidates {
            locks.append(try await Self.lockRevision(revision))
        }
        try Task.checkCancellation()

        var removedDirectories: [String] = []
        var freedBytes: Int64 = 0
        for revision in candidates where FileManager.default.fileExists(atPath: revision.path) {
            let size = Self.allocatedSize(of: revision)
            do {
                try FileManager.default.removeItem(at: revision)
            } catch {
                throw SmithError(
                    code: "model_prune_failed",
                    message: "Could not remove \(revision.path): \(error.localizedDescription)",
                    exitCode: .runtimeOrUncertainFailure
                )
            }
            removedDirectories.append(revision.path)
            freedBytes += size
        }
        CobbleMLRuntime.logger("model-cache").info(
            "Pruned \(removedDirectories.count, privacy: .public) revisions, \(freedBytes, privacy: .public) bytes"
        )
        return ModelPruneReceipt(removedDirectories: removedDirectories, freedBytes: freedBytes)
    }

    private func warmExternally(_ family: ModelFamily, offline: Bool) async throws {
        guard let externalWarmer else {
            throw SmithError(
                code: "capability_not_built",
                message: "This model cache has no audio runtime to warm \(family.rawValue) models with.",
                exitCode: .usageError
            )
        }
        try await externalWarmer(family, offline)
    }

    /// Compiled, verified, and complete: every compiled model is a non-empty directory, every loose file is
    /// present, and no source package is left waiting for verification.
    private func isReady(_ bundle: ModelBundleDescriptor) -> Bool {
        let directory = bundle.modelDirectory(in: cacheRoot)
        func exists(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
        }
        return bundle.looseAssets.allSatisfy { exists($0.relativePath) }
            && bundle.mlpackages.allSatisfy {
                let compiled = directory.appendingPathComponent(ModelBundleDescriptor.compiledName(forPackage: $0))
                return Self.hasNonEmptyDirectory(at: compiled) && !exists($0)
            }
    }

    static func hasNonEmptyDirectory(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              let entries = try? FileManager.default.contentsOfDirectory(atPath: url.path) else {
            return false
        }
        return entries.contains { !$0.hasPrefix(".") }
    }

    /// Passive offline pre-check before touching locks or disk: an offline miss fails immediately without
    /// creating lock directories or waiting on a concurrent online download.
    func requireOfflineReady(_ bundle: ModelBundleDescriptor, checkLoose: Bool = true, packages: [String]) throws {
        let directory = bundle.modelDirectory(in: cacheRoot)
        let files = FileManager.default
        if checkLoose {
            for asset in bundle.looseAssets {
                guard files.fileExists(atPath: directory.appendingPathComponent(asset.relativePath).path) else {
                    throw Self.notCached(bundle)
                }
            }
        }
        for package in packages {
            let compiled = directory.appendingPathComponent(ModelBundleDescriptor.compiledName(forPackage: package))
            let source = directory.appendingPathComponent(package)
            if Self.hasNonEmptyDirectory(at: compiled) { continue }
            guard files.fileExists(atPath: source.path) else { throw Self.notCached(bundle) }
        }
    }

    /// Real directories directly inside `directory`, sorted by name. Symbolic links and hidden entries are
    /// left alone so `prune` only ever removes directories this cache created.
    private static func subdirectories(of directory: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        )) ?? []
        return entries
            .filter { entry in
                let values = try? entry.resourceValues(forKeys: Set(keys))
                return values?.isDirectory == true && values?.isSymbolicLink != true
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func allocatedSize(of directory: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else {
            return 0
        }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else {
                continue
            }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }
}
