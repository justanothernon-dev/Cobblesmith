@preconcurrency import CoreML
import CryptoKit
import Darwin
import Foundation
import os
import SmithCore
import SmithMLContract

extension ModelCacheManager {
    /// Brings one model to its ready state and returns its directory. `recheck` re-hashes loose files and
    /// re-verifies compiled models that are already in place, which is what `warm` asks for.
    func prepare(_ bundle: ModelBundleDescriptor, offline: Bool, recheck: Bool) async throws -> URL {
        if offline { try requireOfflineReady(bundle, packages: bundle.mlpackages) }
        return try await withRevisionLock(for: bundle) {
            let directory = bundle.modelDirectory(in: cacheRoot)
            for asset in bundle.looseAssets {
                try await ensure(asset, of: bundle, in: directory, offline: offline, recheck: recheck)
            }
            // Keep duplicate source files on the cache volume until this preparation finishes all packages.
            let staging = directory.appendingPathComponent(".shared-assets-\(UUID().uuidString)", isDirectory: true)
            let packageAssets = bundle.mlpackages.flatMap { bundle.assets(inPackage: $0) }
            let sharedAssets = Dictionary(grouping: packageAssets, by: \.sha256)
                .filter { $0.value.count > 1 }
                .mapValues { staging.appendingPathComponent($0[0].sha256) }
            defer { try? FileManager.default.removeItem(at: staging) }
            for package in bundle.mlpackages {
                try await ensureCompiled(
                    package, of: bundle, in: directory, offline: offline, recheck: recheck, sharedAssets: sharedAssets
                )
            }
            return directory
        }
    }

    func prepareLoose(_ bundle: ModelBundleDescriptor, offline: Bool) async throws -> URL {
        if offline { try requireOfflineReady(bundle, packages: []) }
        return try await withRevisionLock(for: bundle) {
            let directory = bundle.modelDirectory(in: cacheRoot)
            for asset in bundle.looseAssets {
                try await ensure(asset, of: bundle, in: directory, offline: offline, recheck: false)
            }
            return directory
        }
    }

    func prepareSinglePackage(_ package: String, of bundle: ModelBundleDescriptor, offline: Bool) async throws {
        if offline { try requireOfflineReady(bundle, checkLoose: false, packages: [package]) }
        try await withRevisionLock(for: bundle) {
            let directory = bundle.modelDirectory(in: cacheRoot)
            try await ensureCompiled(package, of: bundle, in: directory, offline: offline, recheck: false)
        }
    }

    private func withRevisionLock<Output>(
        for bundle: ModelBundleDescriptor,
        _ operation: () async throws -> Output
    ) async throws -> Output {
        let descriptor = try await Self.lockRevision(bundle.revisionDirectory(in: cacheRoot), waitIfBusy: true)
        defer { close(descriptor) }
        return try await operation()
    }

    /// The same advisory lock guards prepare and prune, including bundles in subdirectories of a revision.
    /// The lock lives beside `cacheRoot` (outside prunable revisions and outside `cacheRoot` itself so offline
    /// misses never create `cacheRoot`) so CLI and listener processes share one namespace regardless of `TMPDIR`,
    /// and removing a revision cannot replace a held lock's inode.
    static func lockFileURL(for revision: URL) -> URL {
        let canonical = canonicalRevisionPath(revision)
        let digest = SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
        let cacheParent = URL(fileURLWithPath: canonical)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return cacheParent
            .appendingPathComponent(".cobble-ml-locks", isDirectory: true)
            .appendingPathComponent("\(digest).lock")
    }

    static func lockRevision(_ revision: URL, waitIfBusy: Bool = false) async throws -> Int32 {
        try Task.checkCancellation()
        let lockURL = lockFileURL(for: revision)
        let lockDirectory = lockURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: lockDirectory, withIntermediateDirectories: true)
        } catch {
            throw cacheLocked(revision, reason: error.localizedDescription)
        }
        let lockPath = lockURL.path
        let descriptor = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw cacheLocked(revision, reason: String(cString: strerror(errno))) }
        do {
            while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
                let failure = errno
                guard waitIfBusy, failure == EWOULDBLOCK || failure == EAGAIN else {
                    throw cacheLocked(revision, reason: String(cString: strerror(failure)))
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            return descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    private static func canonicalRevisionPath(_ revision: URL) -> String {
        // Resolve the existing ancestor even on the first prepare, when the revision is still absent.
        var ancestor = revision.standardizedFileURL
        var missing: [String] = []
        while ancestor.path != "/", !FileManager.default.fileExists(atPath: ancestor.path) {
            missing.append(ancestor.lastPathComponent)
            ancestor.deleteLastPathComponent()
        }
        return missing.reversed().reduce(ancestor.resolvingSymlinksInPath()) {
            $0.appendingPathComponent($1, isDirectory: true)
        }.path
    }

    private static func cacheLocked(_ revision: URL, reason: String) -> SmithError {
        SmithError(
            code: "model_cache_locked",
            message: "Could not lock the model cache revision at \(revision.path): \(reason)",
            exitCode: .runtimeOrUncertainFailure,
            retrySafe: true
        )
    }

    /// A source package still on disk marks its compiled model as not yet verified, so the package is
    /// removed only after verification passes and a failed verification can recompile without a download.
    private func ensureCompiled(
        _ package: String, of bundle: ModelBundleDescriptor, in directory: URL, offline: Bool, recheck: Bool,
        sharedAssets: [String: URL] = [:]
    ) async throws {
        let files = FileManager.default
        let source = directory.appendingPathComponent(package, isDirectory: true)
        let compiled = directory.appendingPathComponent(
            ModelBundleDescriptor.compiledName(forPackage: package), isDirectory: true
        )
        let sourcePresent = files.fileExists(atPath: source.path)
        if files.fileExists(atPath: compiled.path) {
            guard sourcePresent || recheck else { return }
        } else {
            guard !offline else { throw Self.notCached(bundle) }
            for asset in bundle.assets(inPackage: package) {
                try await ensure(
                    asset, of: bundle, in: directory, offline: false, recheck: true, staged: sharedAssets[asset.sha256]
                )
            }
            try await compile(source, to: compiled, bundle: bundle)
        }
        do {
            try await verify(compiled, bundle: bundle)
        } catch {
            // Without the source package there is nothing to recompile from, so the compiled model stays.
            if files.fileExists(atPath: source.path) { try? files.removeItem(at: compiled) }
            throw error
        }
        try? files.removeItem(at: source)
    }

    /// Compiles into a staging directory on the cache volume, then renames the result into place so a
    /// reader never sees a half-written compiled model.
    private func compile(_ source: URL, to compiled: URL, bundle: ModelBundleDescriptor) async throws {
        let files = FileManager.default
        let signposter = CobbleMLRuntime.signposter("model-cache")
        let interval = signposter.beginInterval("compile")
        defer { signposter.endInterval("compile", interval) }
        let staging = compiled.deletingLastPathComponent()
            .appendingPathComponent(".compile-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: staging) }
        do {
            try files.createDirectory(at: staging, withIntermediateDirectories: true)
            let produced = try await (compiler ?? Self.compileWithCoreML)(source, staging)
            if files.fileExists(atPath: compiled.path) { try files.removeItem(at: compiled) }
            try files.moveItem(at: produced, to: compiled)
        } catch let error as SmithError {
            throw error
        } catch {
            throw SmithError(
                code: "model_compile_failed",
                message: "Could not compile \(source.lastPathComponent) for \(bundle.id): "
                    + error.localizedDescription,
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }

    private func verify(_ compiled: URL, bundle: ModelBundleDescriptor) async throws {
        let signposter = CobbleMLRuntime.signposter("model-cache")
        let interval = signposter.beginInterval("verify")
        defer { signposter.endInterval("verify", interval) }
        do {
            if let verifier {
                try await verifier(compiled)
            } else {
                try await Self.loadEveryFunction(of: compiled, computeUnits: bundle.family.computeUnits)
            }
        } catch let error as SmithError {
            throw error
        } catch {
            throw SmithError(
                code: "corrupt_compiled_model",
                message: "\(compiled.lastPathComponent) for \(bundle.id) did not load: "
                    + error.localizedDescription,
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Run cobble ml warm again. If it keeps failing, delete "
                    + "\(bundle.revisionDirectory(in: cacheRoot).path) first."
            )
        }
    }

    /// Makes one file present and correct, downloading it unless `offline`.
    private func ensure(
        _ asset: ModelAssetDescriptor, of bundle: ModelBundleDescriptor, in directory: URL, offline: Bool,
        recheck: Bool, staged: URL? = nil
    ) async throws {
        let destination = directory.appendingPathComponent(asset.relativePath)
        if try keepsExisting(destination, asset: asset, bundle: bundle, offline: offline, recheck: recheck) {
            return
        }
        if let staged {
            if !FileManager.default.fileExists(atPath: staged.path) {
                try await fetch(asset, of: bundle, to: staged)
            }
            try await store(asset, of: bundle, to: destination) { partial in
                try FileManager.default.copyItem(at: staged, to: partial)
            }
        } else {
            try await fetch(asset, of: bundle, to: destination)
        }
    }

    /// Whether the copy on disk can stay. Offline, a missing or damaged file is an error, not a download.
    private func keepsExisting(
        _ destination: URL, asset: ModelAssetDescriptor, bundle: ModelBundleDescriptor, offline: Bool,
        recheck: Bool
    ) throws -> Bool {
        guard FileManager.default.fileExists(atPath: destination.path) else {
            if offline { throw Self.notCached(bundle) }
            return false
        }
        guard recheck else { return true }
        let actual = try Self.checksum(of: destination)
        if actual != asset.sha256, offline { throw Self.checksumMismatch(asset, of: bundle, actual: actual) }
        return actual == asset.sha256
    }

    /// Downloads beside the destination, checks the SHA-256, and only then renames the file into place.
    private func fetch(_ asset: ModelAssetDescriptor, of bundle: ModelBundleDescriptor, to destination: URL)
    async throws {
        guard let url = bundle.remoteURL(for: asset) else {
            throw Self.downloadFailed(asset, of: bundle, reason: "its download URL is not valid")
        }
        try await store(asset, of: bundle, to: destination) { partial in
            if let downloader {
                try await downloader(url).write(to: partial)
            } else {
                try await Self.download(url, to: partial)
            }
            let actual = try Self.checksum(of: partial)
            guard actual == asset.sha256 else { throw Self.checksumMismatch(asset, of: bundle, actual: actual) }
        }
    }

    private func store(
        _ asset: ModelAssetDescriptor, of bundle: ModelBundleDescriptor, to destination: URL,
        write: (URL) async throws -> Void
    ) async throws {
        let files = FileManager.default
        let partial = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).partial")
        defer { try? files.removeItem(at: partial) }
        do {
            try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await write(partial)
        } catch let error as SmithError {
            throw error
        } catch {
            throw Self.downloadFailed(asset, of: bundle, reason: error.localizedDescription)
        }
        // rename(2) replaces any earlier copy in one step.
        guard rename(partial.path, destination.path) == 0 else {
            throw Self.downloadFailed(asset, of: bundle, reason: String(cString: strerror(errno)))
        }
        CobbleMLRuntime.logger("model-cache").info(
            "Stored \(asset.relativePath, privacy: .public) for \(bundle.id, privacy: .public)"
        )
    }

    // MARK: - Live Core ML and network defaults

    /// Streams to a temporary file, so multi-gigabyte weights never sit in memory.
    private static func download(_ url: URL, to destination: URL) async throws {
        let (temporary, response) = try await URLSession.shared.download(from: url)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw SmithError(
                code: "model_download_failed",
                message: "Downloading \(url.absoluteString) returned HTTP \(status).",
                exitCode: .runtimeOrUncertainFailure,
                retrySafe: true
            )
        }
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    private static let compileWithCoreML: Compiler = { package, destinationDirectory in
        let temporary = try await MLModel.compileModel(at: package)
        let compiled = destinationDirectory.appendingPathComponent(
            ModelBundleDescriptor.compiledName(forPackage: package.lastPathComponent), isDirectory: true
        )
        try FileManager.default.moveItem(at: temporary, to: compiled)
        return compiled
    }

    /// Loads the model once per function on the compute units it will run on. That proves the compiled
    /// model is usable and pays the first-load device compile now instead of on the first request.
    private static func loadEveryFunction(of compiled: URL, computeUnits: MLComputeUnits) async throws {
        let functionNames = try await MLModelAsset(url: compiled).functionNames
        for functionName in functionNames.isEmpty ? [nil] : functionNames.map(Optional.some) {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = computeUnits
            configuration.functionName = functionName
            _ = try await MLModel.load(contentsOf: compiled, configuration: configuration)
        }
    }

    static func checksum(of file: URL) throws -> String {
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var digest = SHA256()
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                digest.update(data: chunk)
            }
            return digest.finalize().map { String(format: "%02x", $0) }.joined()
        } catch {
            throw SmithError(
                code: "model_cache_unreadable",
                message: "Could not read \(file.path): \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }

    // MARK: - Typed failures

    static func notCached(_ bundle: ModelBundleDescriptor) -> SmithError {
        SmithError(
            code: "model_not_cached",
            message: "\(bundle.id) is not in the local model cache and downloads are disabled.",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Run cobble ml warm --models \(bundle.family.rawValue) without --offline first."
        )
    }

    private static func checksumMismatch(
        _ asset: ModelAssetDescriptor, of bundle: ModelBundleDescriptor, actual: String
    ) -> SmithError {
        SmithError(
            code: "checksum_mismatch",
            message: "\(asset.relativePath) for \(bundle.id) has SHA-256 \(actual), expected \(asset.sha256).",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Run cobble ml warm again to download a fresh copy."
        )
    }

    private static func downloadFailed(
        _ asset: ModelAssetDescriptor, of bundle: ModelBundleDescriptor, reason: String
    ) -> SmithError {
        SmithError(
            code: "model_download_failed",
            message: "Could not download \(asset.relativePath) for \(bundle.id): \(reason)",
            exitCode: .runtimeOrUncertainFailure,
            retrySafe: true
        )
    }
}

extension ModelFamily {
    /// Where each Core ML family runs. Text embeddings take the Neural Engine; photo scoring and
    /// classification take the GPU so they never contend with it.
    var computeUnits: MLComputeUnits {
        switch self {
        case .embeddings: .cpuAndNeuralEngine
        case .siglip2, .d3Mini, .embeddingsMedia: .cpuAndGPU
        case .asr, .tts: .all
        }
    }
}
