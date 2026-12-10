import CobbleMLRuntime
import CryptoKit
import Darwin
import Foundation
import SmithCore
import SmithMLContract
import Synchronization
import Testing

@Suite("Model cache manifest, checksums, and readiness")
struct ModelCacheManagerUnitTests {
    @Test("The manifest pins each model to its repository, commit, and complete source packages")
    func manifestPinsRepositoriesAndRevisions() throws {
        let text = ModelManifest.embeddingGemma2Text
        #expect(ModelManifest.embeddingGemma2TextModelID == "embeddinggemma-2-coreml-70fcf18f")
        #expect(text.repository == "FluidInference/embeddinggemma-2-coreml")
        #expect(text.revision == "70fcf18f32c8cffc173fea982d5652d0bd1de8ea")
        #expect(text.mlpackages == ["EmbeddingGemma2Text.mlpackage"])
        #expect(text.looseAssets.map(\.relativePath) == ["config.json", "tokenizer.json", "embeddings.bf16"])
        #expect(ModelManifest.bundles(for: .embeddings) == [text])

        let siglip = try #require(ModelManifest.bundles(for: .siglip2).first)
        #expect(siglip.repository == "FluidInference/siglip2-base-patch16-256-coreml")
        #expect(siglip.revision == "524a5a7d666f23002853831915cf1cc13734f73f")

        let mini = try #require(ModelManifest.bundles(for: .d3Mini).first)
        #expect(mini.repository == "FluidInference/d3-coreml")
        #expect(mini.revision == "31d0a53b53fcabba866acd261bb9209280098509")
        #expect(mini.remoteSubdirectory == "mini")
        #expect(mini.mlpackages.count == 6)
        let tokenizer = try #require(mini.assets.first { $0.relativePath == "tokenizer.json" })
        #expect(mini.remoteURL(for: tokenizer)?.absoluteString
            == "https://huggingface.co/FluidInference/d3-coreml/resolve/\(mini.revision)/mini/tokenizer.json")
        let cacheRoot = URL(fileURLWithPath: "/cache", isDirectory: true)
        #expect(mini.modelDirectory(in: cacheRoot).path == "/cache/d3-coreml/\(mini.revision)/mini")
        #expect(mini.revisionDirectory(in: cacheRoot).path == "/cache/d3-coreml/\(mini.revision)")
        #expect(ModelCacheManager().cacheRoot.path.hasSuffix("/Library/Caches/Cobblesmith/models"))
        #expect(ModelManifest.embeddingGemma2Audio.revision == EmbeddingGemma2MediaRevisions.audioRevision)
        #expect(ModelManifest.embeddingGemma2Vision.revision == EmbeddingGemma2MediaRevisions.visionRevision)
    }

    @Test("Every pinned model has well-formed digests, whole source packages, and a revision prune keeps")
    func manifestEntriesAreComplete() {
        #expect(ModelManifest.bundles(for: .asr).isEmpty)
        #expect(ModelManifest.bundles(for: .tts).isEmpty)
        for bundle in ModelManifest.allBundles {
            #expect(ModelManifest.isReferenced(repoSlug: bundle.repoSlug, revision: bundle.revision))
            #expect(bundle.id.hasSuffix("-" + bundle.revision.prefix(8)))
            for asset in bundle.assets {
                #expect(asset.sha256.count == 64 && asset.sha256.allSatisfy(\.isHexDigit), "\(asset.relativePath)")
            }
            for package in bundle.mlpackages {
                #expect(bundle.assets(inPackage: package).count == 3, "\(bundle.id) \(package)")
            }
        }
        let unknownRevision = String(repeating: "0", count: 40)
        #expect(!ModelManifest.isReferenced(repoSlug: "embeddinggemma-2-coreml", revision: unknownRevision))
    }

    @Test("A download whose SHA-256 differs fails with checksum_mismatch and stores nothing")
    func checksumMismatchStoresNothing() async throws {
        let fixture = try CacheFixture()
        defer { fixture.remove() }
        let manager = fixture.manager(downloader: { _ in Data("tampered".utf8) })

        let error = await #expect(throws: SmithError.self) {
            _ = try await manager.warm(families: [.embeddings])
        }
        #expect(error?.code == "checksum_mismatch")
        #expect(error?.exitCode == .runtimeOrUncertainFailure)
        #expect(fixture.storedFiles().isEmpty)
        #expect(manager.cachedModelIDs().isEmpty)
    }

    @Test("Asking for tts without text-to-speech built fails before anything is downloaded or warmed")
    func textToSpeechNeedsItsTrait() async throws {
        let fixture = try CacheFixture()
        defer { fixture.remove() }
        let manager = fixture.manager(ttsCompiled: false)

        let error = await #expect(throws: SmithError.self) {
            _ = try await manager.warm(families: [.embeddings, .tts])
        }
        #expect(error?.code == "capability_not_built")
        #expect(error?.exitCode == .usageError)
        #expect(error?.remediation?.contains("--traits MLAudioTTS") == true)
        #expect(fixture.downloads.value == 0)
        #expect(fixture.externalWarms.isEmpty)
    }

    @Test("With text-to-speech built, a default warm also warms tts and passes the offline flag through")
    func defaultWarmIncludesTextToSpeechWhenBuilt() async throws {
        let fixture = try CacheFixture()
        defer { fixture.remove() }
        let online = try await fixture.manager(ttsCompiled: true).warm()
        #expect(online.warmedFamilies == [.embeddings, .asr, .tts])
        #expect(online.compiledBundles == [fixture.bundle.id])
        #expect(online.cacheRoot == fixture.root.path)

        let offline = try await fixture.manager(ttsCompiled: true).warm(families: [.tts, .tts, .asr], offline: true)
        #expect(offline.warmedFamilies == [.tts, .asr])
        #expect(offline.compiledBundles.isEmpty)
        #expect(fixture.externalWarms == ["asr:false", "tts:false", "tts:true", "asr:true"])
    }

    @Test("A warmed model is reused offline without another download, compile, or verification")
    func readyModelLoadsOfflineWithoutRework() async throws {
        let fixture = try CacheFixture()
        defer { fixture.remove() }
        #expect(fixture.manager().cachedModelIDs().isEmpty)
        _ = try await fixture.manager().warm(families: [.embeddings])
        #expect(fixture.manager().cachedModelIDs() == [fixture.bundle.id])
        #expect(fixture.counts == [2, 1, 1])

        let directory = try await fixture.manager().modelDirectory(for: fixture.bundle, offline: true)
        #expect(directory == fixture.bundle.modelDirectory(in: fixture.root))
        #expect(fixture.counts == [2, 1, 1])

        // warm verifies a cached model again, which is what pays a fresh device compile after an OS update.
        _ = try await fixture.manager().warm(families: [.embeddings], offline: true)
        #expect(fixture.counts == [2, 1, 2])
    }

    @Test("warm re-hashes cached files: offline reports the damage, online replaces the file")
    func damagedCachedFileIsDetected() async throws {
        let fixture = try CacheFixture()
        defer { fixture.remove() }
        _ = try await fixture.manager().warm(families: [.embeddings])
        let tokenizer = fixture.bundle.modelDirectory(in: fixture.root).appendingPathComponent("tokenizer.json")
        try Data("damaged".utf8).write(to: tokenizer)

        let error = await #expect(throws: SmithError.self) {
            _ = try await fixture.manager().warm(families: [.embeddings], offline: true)
        }
        #expect(error?.code == "checksum_mismatch")

        _ = try await fixture.manager().warm(families: [.embeddings])
        #expect(try Data(contentsOf: tokenizer) == fixture.payloads["tokenizer.json"])
        #expect(fixture.downloads.value == 3)
    }

    @Test("A compiled model left beside its source package is verified before it counts as cached")
    func interruptedWarmIsFinishedOnNextUse() async throws {
        let fixture = try CacheFixture()
        defer { fixture.remove() }
        _ = try await fixture.manager().warm(families: [.embeddings])
        let source = fixture.bundle.modelDirectory(in: fixture.root)
            .appendingPathComponent("Synthetic.mlpackage", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        #expect(fixture.manager().cachedModelIDs().isEmpty)

        _ = try await fixture.manager().modelDirectory(for: fixture.bundle, offline: true)
        #expect(fixture.verifications.value == 2)
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(fixture.manager().cachedModelIDs() == [fixture.bundle.id])
    }

    @Test("prune keeps revisions the pinned manifest uses and leaves files and links alone")
    func pruneKeepsManifestRevisions() async throws {
        let fixture = try CacheFixture()
        defer { fixture.remove() }
        #expect(try await fixture.manager().prune() == ModelPruneReceipt(removedDirectories: [], freedBytes: 0))

        let files = FileManager.default
        let pinned = ModelManifest.sigLIP2Base256.revisionDirectory(in: fixture.root)
        let stale = fixture.root.appendingPathComponent("retired-model/1111111111111111111111111111111111111111")
        let outside = fixture.root.deletingLastPathComponent()
            .appendingPathComponent("outside-\(fixture.root.lastPathComponent)", isDirectory: true)
        defer { try? files.removeItem(at: outside) }
        for directory in [pinned, stale, outside] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(repeating: 0x5A, count: 8_192).write(to: directory.appendingPathComponent("weights.bin"))
        }
        let link = stale.deletingLastPathComponent().appendingPathComponent("linked")
        try files.createSymbolicLink(at: link, withDestinationURL: outside)
        let note = fixture.root.appendingPathComponent("retired-model/notes.txt")
        try Data("keep".utf8).write(to: note)

        let receipt = try await fixture.manager().prune()
        #expect(receipt.removedDirectories.count == 1)
        #expect(receipt.removedDirectories.first?.hasSuffix("retired-model/1111111111111111111111111111111111111111")
            == true)
        #expect(receipt.freedBytes >= 8_192)
        #expect(!files.fileExists(atPath: stale.path))
        #expect(files.fileExists(atPath: pinned.appendingPathComponent("weights.bin").path))
        #expect(files.fileExists(atPath: outside.appendingPathComponent("weights.bin").path))
        #expect(files.fileExists(atPath: note.path))
    }

    @Test("S-12: all prepare entry points fail closed if the revision lock cannot be opened")
    func prepareFailsClosedWhenLockCannotOpen() async throws {
        let fixture = try CacheFixture()
        defer { fixture.remove() }
        let alias = try fixture.makeRootAlias()
        let revision = fixture.bundle.revisionDirectory(in: fixture.root)
        let lock = revisionLockURL(revision)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: lock) }

        let manager = fixture.manager(cacheRoot: alias)
        let full = await #expect(throws: SmithError.self) {
            _ = try await manager.modelDirectory(for: fixture.bundle)
        }
        let loose = await #expect(throws: SmithError.self) {
            _ = try await manager.prepareLooseAssets(for: fixture.bundle)
        }
        let package = await #expect(throws: SmithError.self) {
            try await manager.preparePackage("Synthetic.mlpackage", of: fixture.bundle)
        }
        #expect([full?.code, loose?.code, package?.code] == Array(repeating: "model_cache_locked", count: 3))
        #expect(fixture.counts == [0, 0, 0])
        #expect(!FileManager.default.fileExists(atPath: revision.path))
    }

    @Test("S-12: a contended later revision is locked through a cache alias and leaves all candidates untouched")
    func pruneLocksAllCandidatesBeforeRemovingAny() async throws {
        let fixture = try CacheFixture()
        defer { fixture.remove() }
        let files = FileManager.default
        let alias = try fixture.makeRootAlias()
        let candidates = ["first", "second"].map {
            fixture.root.appendingPathComponent("models/retired/\($0)", isDirectory: true)
        }
        for revision in candidates {
            try files.createDirectory(at: revision, withIntermediateDirectories: true)
            try Data(revision.lastPathComponent.utf8).write(to: revision.appendingPathComponent("weights.bin"))
        }
        let manager = ModelCacheManager(cacheRoot: alias.appendingPathComponent("models"), bundles: [fixture.bundle])
        let lock = revisionLockURL(candidates[1])
        try files.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        try #require(descriptor >= 0)
        defer {
            close(descriptor)
            try? files.removeItem(at: lock)
        }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)

        let failure = await #expect(throws: SmithError.self) { _ = try await manager.prune() }
        #expect(failure?.code == "model_cache_locked")
        for revision in candidates {
            #expect(try Data(contentsOf: revision.appendingPathComponent("weights.bin"))
                == Data(revision.lastPathComponent.utf8))
        }

        try #require(flock(descriptor, LOCK_UN) == 0)
        let receipt = try await manager.prune()
        #expect(receipt.removedDirectories.map { URL(fileURLWithPath: $0).lastPathComponent }
            == candidates.map(\.lastPathComponent))
        #expect(candidates.allSatisfy { !files.fileExists(atPath: $0.path) })
    }
}

func revisionLockURL(_ revision: URL) -> URL {
    let canonical = revision.standardizedFileURL.resolvingSymlinksInPath()
    let digest = SHA256.hash(data: Data(canonical.path.utf8))
        .map { String(format: "%02x", $0) }.joined()
    return canonical
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent(".cobble-ml-locks/\(digest).lock")
}

/// A temporary cache with one invented model, and counters for every download, compile, and verification.
private final class CacheFixture: Sendable {
    let root: URL
    let bundle: ModelBundleDescriptor
    let payloads: [String: Data]
    let downloads = LockedCounter()
    let compiles = LockedCounter()
    let verifications = LockedCounter()
    private let warmed = Mutex<[String]>([])

    private var alias: URL {
        root.deletingLastPathComponent().appendingPathComponent("alias-\(root.lastPathComponent)", isDirectory: true)
    }

    var externalWarms: [String] { warmed.withLock { $0 } }
    /// Downloads, compiles, and verifications so far.
    var counts: [Int] { [downloads.value, compiles.value, verifications.value] }

    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("cbl-cache-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let files = [
            "tokenizer.json": Data(#"{"version":"1.0"}"#.utf8),
            "Synthetic.mlpackage/Manifest.json": Data(#"{"rootModelIdentifier":"1"}"#.utf8)
        ]
        payloads = files
        bundle = ModelBundleDescriptor(
            id: "synthetic-coreml-aaaaaaaa",
            family: .embeddings,
            repository: "example/synthetic-coreml",
            repoSlug: "synthetic-coreml",
            revision: String(repeating: "a", count: 40),
            mlpackages: ["Synthetic.mlpackage"],
            assets: files.keys.sorted().map { path in
                let digest = SHA256.hash(data: files[path] ?? Data()).map { String(format: "%02x", $0) }.joined()
                return ModelAssetDescriptor(relativePath: path, sha256: digest)
            }
        )
    }

    func makeRootAlias() throws -> URL {
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        return alias
    }

    func remove() {
        try? FileManager.default.removeItem(at: alias)
        try? FileManager.default.removeItem(at: root)
    }

    func manager(
        cacheRoot: URL? = nil, ttsCompiled: Bool = false, downloader: ModelCacheManager.Downloader? = nil
    ) -> ModelCacheManager {
        ModelCacheManager(
            cacheRoot: cacheRoot ?? root,
            bundles: [bundle],
            ttsCompiled: ttsCompiled,
            downloader: downloader ?? { [self] url in
                downloads.increment()
                guard let payload = payloads.first(where: { url.path.hasSuffix($0.key) })?.value else {
                    throw SmithError(code: "missing_fixture", message: "Unexpected URL \(url)")
                }
                return payload
            },
            compiler: { [self] package, destination in
                compiles.increment()
                let compiled = destination.appendingPathComponent(
                    package.deletingPathExtension().lastPathComponent + ".mlmodelc", isDirectory: true
                )
                try FileManager.default.createDirectory(at: compiled, withIntermediateDirectories: true)
                try Data("compiled".utf8).write(to: compiled.appendingPathComponent("coremldata.bin"))
                return compiled
            },
            verifier: { [self] _ in verifications.increment() },
            externalWarmer: { [self] family, offline in
                warmed.withLock { $0.append("\(family.rawValue):\(offline)") }
            }
        )
    }

    /// Every regular file under the cache root, as a path relative to it.
    func storedFiles() -> [String] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            return []
        }
        return enumerator.compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map(\.lastPathComponent)
    }
}
