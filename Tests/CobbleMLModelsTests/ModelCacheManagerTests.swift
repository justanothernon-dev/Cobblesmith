import CobbleMLRuntime
import CryptoKit
import Foundation
import SmithCore
import SmithMLContract
import Synchronization
import Testing

@Suite("Model Cache Lifecycle and Coalesced Cold Embeddings")
struct ModelCacheManagerTests {
    @Test("S-16: Default warm selects embeddings and asr (+ tts when built), skipping siglip2 and d3-mini")
    func defaultWarmSelectsOnlyCompactFamilies() {
        #expect(ModelCacheManager.defaultFamilies(ttsCompiled: false) == [.embeddings, .asr])
        #expect(ModelCacheManager.defaultFamilies(ttsCompiled: true) == [.embeddings, .asr, .tts])

        #expect(!ModelManifest.bundles(for: .embeddings).isEmpty)
        #expect(!ModelManifest.bundles(for: .siglip2).isEmpty)
        #expect(!ModelManifest.bundles(for: .d3Mini).isEmpty)
        #expect(ModelManifest.embeddingGemma2TextModelID.hasPrefix("embeddinggemma-2-coreml-"))
    }

    @Test("S-16: warm verifies SHA-256, compiles mlmodelc, removes mlpackage after verify, and prunes")
    func warmCompilesAndDeletesMLPackageAfterVerifyAndPruneRemovesStaleRevisions() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s16-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let syntheticBundle = Self.makeSyntheticEmbeddingsBundle()
        let externalFamilies = LockedBox<[ModelFamily]>([])
        let manager = Self.makeVerifyingCacheManager(
            cacheRoot: tempRoot,
            bundle: syntheticBundle,
            externalFamilies: externalFamilies
        )

        let receipt = try await manager.warm(families: nil, offline: false)
        #expect(receipt.warmedFamilies == [.embeddings, .asr])
        #expect(externalFamilies.value == [.asr])

        let revDir = tempRoot
            .appendingPathComponent(syntheticBundle.descriptor.repoSlug, isDirectory: true)
            .appendingPathComponent(syntheticBundle.descriptor.revision, isDirectory: true)
        let compiledDir = revDir.appendingPathComponent("SyntheticEmbed.mlmodelc", isDirectory: true)
        let sourcePackageDir = revDir.appendingPathComponent("SyntheticEmbed.mlpackage", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: compiledDir.path))
        #expect(!FileManager.default.fileExists(atPath: sourcePackageDir.path))

        let staleDir = tempRoot
            .appendingPathComponent(syntheticBundle.descriptor.repoSlug, isDirectory: true)
            .appendingPathComponent("0000000000000000000000000000000000000000", isDirectory: true)
        try FileManager.default.createDirectory(at: staleDir, withIntermediateDirectories: true)
        try Data(repeating: 0xAB, count: 4_096).write(to: staleDir.appendingPathComponent("old.bin"))

        let pruneReceipt = try await manager.prune()
        #expect(pruneReceipt.removedDirectories.contains(where: { $0.contains("0000000000000000") }))
        #expect(pruneReceipt.freedBytes >= 4_096)
        #expect(!FileManager.default.fileExists(atPath: staleDir.path))
        #expect(FileManager.default.fileExists(atPath: compiledDir.path))
    }

    @Test("S-16: warm preserves mlpackage if verification fails and offline mode throws model_not_cached")
    func warmPreservesPackageOnVerifyFailureAndOfflineFailsWhenUncached() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s16-fail-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let syntheticBundle = Self.makeSyntheticEmbeddingsBundle()
        let offlineManager = ModelCacheManager(cacheRoot: tempRoot, bundles: [syntheticBundle.descriptor])
        do {
            _ = try await offlineManager.warm(families: [.embeddings], offline: true)
            Issue.record("Expected offline warm on empty cache to throw model_not_cached")
        } catch let error as SmithError {
            #expect(error.code == "model_not_cached")
        }

        let failingVerifierManager = ModelCacheManager(
            cacheRoot: tempRoot,
            bundles: [syntheticBundle.descriptor],
            downloader: { url in
                syntheticBundle.payloadsBySuffix.first { url.path.hasSuffix($0.key) }?.value ?? Data()
            },
            compiler: { _, destinationDir in
                let compiledURL = destinationDir.appendingPathComponent("SyntheticEmbed.mlmodelc", isDirectory: true)
                try FileManager.default.createDirectory(at: compiledURL, withIntermediateDirectories: true)
                return compiledURL
            },
            verifier: { _ in
                throw SmithError(code: "corrupt_compiled_model", message: "Verification failed")
            }
        )

        do {
            _ = try await failingVerifierManager.warm(families: [.embeddings], offline: false)
            Issue.record("Expected failing verifier to throw")
        } catch let error as SmithError {
            #expect(error.code == "corrupt_compiled_model")
        }

        let sourcePackageDir = tempRoot
            .appendingPathComponent(syntheticBundle.descriptor.repoSlug, isDirectory: true)
            .appendingPathComponent(syntheticBundle.descriptor.revision, isDirectory: true)
            .appendingPathComponent("SyntheticEmbed.mlpackage", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: sourcePackageDir.path))
    }

    @Test("S-12: warm downloads a shared vision weight once across three source packages")
    func sharedVisionWeightDownloadsOncePerPrepare() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-shared-weights-\(UUID().uuidString)", isDirectory: true)
        let files = FileManager.default
        defer { try? files.removeItem(at: root) }
        let weights = Data("identical vision weights".utf8)
        let checksum = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
        let packages = ["vision_P320.mlpackage", "vision_P1536.mlpackage", "vision_P3072.mlpackage"]
        let weightPath = "Data/com.apple.CoreML/weights/weight.bin"
        let bundle = ModelBundleDescriptor(
            id: "synthetic-vision", family: .d3Mini, repository: "example/d3", repoSlug: "d3",
            revision: "fixture-revision", remoteSubdirectory: "mini", mlpackages: packages,
            assets: packages.map { ModelAssetDescriptor(relativePath: "\($0)/\(weightPath)", sha256: checksum) }
        )
        let downloads = LockedBox<[URL]>([])
        let manager = ModelCacheManager(
            cacheRoot: root, bundles: [bundle],
            downloader: { url in
                downloads.withLock { $0.append(url) }
                return weights
            },
            compiler: { source, staging in
                #expect(try Data(contentsOf: source.appendingPathComponent(weightPath)) == weights)
                let compiled = staging.appendingPathComponent("Vision.mlmodelc", isDirectory: true)
                try FileManager.default.createDirectory(at: compiled, withIntermediateDirectories: true)
                return compiled
            },
            verifier: { _ in }
        )

        _ = try await manager.warm(families: [.d3Mini])

        #expect(downloads.value.count == 1)
        let directory = bundle.modelDirectory(in: root)
        #expect(try files.contentsOfDirectory(atPath: directory.path).sorted()
            == packages.map(ModelBundleDescriptor.compiledName(forPackage:)).sorted())
    }

    @Test("S-06: Four parallel 32-text cold embedding requests coalesce into a single model load")
    func fourConcurrentColdLoadsCoalesceToSingleModelInstance() async throws {
        let loadCount = LockedBox(0)
        let activeEmbeds = LockedBox(0)
        let maxConcurrentEmbeds = LockedBox(0)
        let service = Self.makeCoalescedTestService(
            loadCount: loadCount,
            activeEmbeds: activeEmbeds,
            maxConcurrentEmbeds: maxConcurrentEmbeds
        )

        let batches = try await withThrowingTaskGroup(of: (Int, EmbeddedTextBatch).self) { group in
            for caller in 0..<4 {
                group.addTask {
                    let texts = (0..<32).map { "caller-\(caller)-item-\($0)" }
                    return (caller, try await service.embed(texts: texts))
                }
            }
            var collected: [Int: EmbeddedTextBatch] = [:]
            for try await (caller, batch) in group {
                collected[caller] = batch
            }
            return collected
        }

        #expect(loadCount.value == 1)
        #expect(maxConcurrentEmbeds.value == 1)
        #expect(batches.count == 4)
        for caller in 0..<4 {
            let batch = try #require(batches[caller])
            #expect(batch.modelID == "embeddinggemma-2-coreml-stub1")
            #expect(batch.vectors.count == 32)
            #expect(batch.vectors.allSatisfy { $0.count == 768 })
        }
    }

    private struct SyntheticBundle {
        let descriptor: ModelBundleDescriptor
        let payloadsBySuffix: [String: Data]
    }

    private static func makeVerifyingCacheManager(
        cacheRoot: URL,
        bundle: SyntheticBundle,
        externalFamilies: LockedBox<[ModelFamily]>
    ) -> ModelCacheManager {
        ModelCacheManager(
            cacheRoot: cacheRoot,
            bundles: [bundle.descriptor],
            ttsCompiled: false,
            downloader: { url in
                guard let payload = bundle.payloadsBySuffix.first(where: { url.path.hasSuffix($0.key) })?.value else {
                    throw SmithError(code: "missing_fixture", message: "Unexpected URL \(url)")
                }
                return payload
            },
            compiler: { mlpackageURL, destinationDir in
                #expect(FileManager.default.fileExists(atPath: mlpackageURL.path))
                let compiledURL = destinationDir.appendingPathComponent("SyntheticEmbed.mlmodelc", isDirectory: true)
                try FileManager.default.createDirectory(at: compiledURL, withIntermediateDirectories: true)
                try Data("compiled-weights".utf8).write(to: compiledURL.appendingPathComponent("coremldata.bin"))
                return compiledURL
            },
            verifier: { compiledURL in
                let binPath = compiledURL.appendingPathComponent("coremldata.bin").path
                #expect(FileManager.default.fileExists(atPath: binPath))
            },
            externalWarmer: { family, _ in
                externalFamilies.withLock { $0.append(family) }
            }
        )
    }

    private static func makeCoalescedTestService(
        loadCount: LockedBox<Int>,
        activeEmbeds: LockedBox<Int>,
        maxConcurrentEmbeds: LockedBox<Int>
    ) -> TextEmbeddingService {
        TextEmbeddingService {
            try await Task.sleep(for: .milliseconds(60))
            let instanceNumber = loadCount.withLock { count -> Int in
                count += 1
                return count
            }
            return StubTextEmbeddingBackend(
                modelID: "embeddinggemma-2-coreml-stub\(instanceNumber)",
                onEmbed: { texts in
                    let concurrent = activeEmbeds.withLock { current -> Int in
                        current += 1
                        return current
                    }
                    maxConcurrentEmbeds.withLock { peak in
                        if concurrent > peak { peak = concurrent }
                    }
                    try await Task.sleep(for: .milliseconds(15))
                    activeEmbeds.withLock { $0 -= 1 }
                    let vectors = texts.indices.map { idx -> [Float] in
                        var vec = [Float](repeating: 0, count: 768)
                        vec[idx % 768] = 1.0
                        return vec
                    }
                    return EmbeddedTextBatch(
                        modelID: "embeddinggemma-2-coreml-stub\(instanceNumber)",
                        vectors: vectors,
                        promptTokens: texts.count * 8
                    )
                }
            )
        }
    }

    private static func makeSyntheticEmbeddingsBundle() -> SyntheticBundle {
        let tokenizerBytes = Data("{\"version\":\"1.0\"}".utf8)
        let manifestBytes = Data("{\"rootModelIdentifier\":\"1\"}".utf8)
        let payloads: [String: Data] = [
            "tokenizer.json": tokenizerBytes,
            "SyntheticEmbed.mlpackage/Manifest.json": manifestBytes
        ]
        let assets = payloads.keys.sorted().map { path in
            let digest = SHA256.hash(data: payloads[path] ?? Data())
                .map { String(format: "%02x", $0) }
                .joined()
            return ModelAssetDescriptor(relativePath: path, sha256: digest)
        }
        let descriptor = ModelBundleDescriptor(
            id: "embeddinggemma-2-coreml-synthetic",
            family: .embeddings,
            repository: "FluidInference/embeddinggemma-2-coreml",
            repoSlug: "embeddinggemma-2-coreml",
            revision: "70fcf18f32c8cffc173fea982d5652d0bd1de8ea",
            mlpackages: ["SyntheticEmbed.mlpackage"],
            assets: assets
        )
        return SyntheticBundle(descriptor: descriptor, payloadsBySuffix: payloads)
    }
}

private final class LockedBox<Value: Sendable>: Sendable {
    private let mutex: Mutex<Value>

    init(_ initial: Value) {
        mutex = Mutex(initial)
    }

    var value: Value {
        mutex.withLock { $0 }
    }

    @discardableResult
    func withLock<Result: Sendable>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        try mutex.withLock { state in
            try body(&state)
        }
    }
}

private struct StubTextEmbeddingBackend: TextEmbeddingBackend {
    let modelID: String
    let onEmbed: @Sendable ([String]) async throws -> EmbeddedTextBatch

    func embed(texts: [String]) async throws -> EmbeddedTextBatch {
        try await onEmbed(texts)
    }
}
