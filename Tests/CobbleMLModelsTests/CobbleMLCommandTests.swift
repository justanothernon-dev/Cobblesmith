import CobbleMLRuntime
import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

/// Runs the built cobble-ml against an empty, isolated home directory, so nothing is downloaded and the
/// real model cache is never read.
@Suite("cobble-ml warm, prune, embed, and status")
struct CobbleMLCommandTests {
    @Test("embed --offline with no cached model fails with model_not_cached, from flags and from stdin")
    func embedOfflineWithoutACachedModel() async throws {
        let fixture = try await CommandFixture()
        defer { fixture.remove() }

        let fromFlags = try await fixture.run(["embed", "--offline", "--text", "task: search result | query: tea"])
        #expect(fromFlags.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
        #expect(try fromFlags.errorCode() == "model_not_cached")
        #expect(fromFlags.stderr.isEmpty)

        let fromStandardInput = try await fixture.run(["embed", "--offline"], input: #"{"texts":["one","two"]}"#)
        #expect(fromStandardInput.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
        #expect(try fromStandardInput.errorCode() == "model_not_cached")
    }

    @Test("embed rejects an empty or malformed request as a usage error before touching any model")
    func embedRejectsBadRequests() async throws {
        let fixture = try await CommandFixture()
        defer { fixture.remove() }
        for input in ["", #"{"texts":[]}"#, #"{"prompt":"one"}"#] {
            let run = try await fixture.run(["embed", "--offline"], input: input)
            #expect(run.exitCode == SmithExitCode.usageError.rawValue, "\(input)")
            #expect(try run.errorCode() == "invalid_embed_request", "\(input)")
        }
    }

    @Test("warm --offline with an empty cache fails with model_not_cached, and unknown families are refused")
    func warmOfflineAndUnknownFamilies() async throws {
        let fixture = try await CommandFixture()
        defer { fixture.remove() }

        let offline = try await fixture.run(["warm", "--offline", "--models", "embeddings"])
        #expect(offline.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
        #expect(try offline.errorCode() == "model_not_cached")

        let unknown = try await fixture.run(["warm", "--offline", "--models", "embeddings,llama"])
        #expect(unknown.exitCode == SmithExitCode.usageError.rawValue)
        #expect(try unknown.errorCode() == "usage_error")
        #expect(unknown.stdout.contains("llama"))
        #expect(!FileManager.default.fileExists(atPath: fixture.cacheRoot.path))
    }

    @Test("prune removes a stale revision under the home cache and status lists a ready Core ML model")
    func pruneAndStatusReadTheHomeCache() async throws {
        let fixture = try await CommandFixture()
        defer { fixture.remove() }
        let files = FileManager.default
        let text = ModelManifest.embeddingGemma2Text
        let ready = text.modelDirectory(in: fixture.cacheRoot)
        let compiled = ready.appendingPathComponent("EmbeddingGemma2Text.mlmodelc", isDirectory: true)
        try files.createDirectory(at: compiled, withIntermediateDirectories: true)
        try Data("compiled".utf8).write(to: compiled.appendingPathComponent("coremldata.bin"))
        for asset in text.looseAssets {
            try Data("placeholder".utf8).write(to: ready.appendingPathComponent(asset.relativePath))
        }
        let stale = fixture.cacheRoot.appendingPathComponent("\(text.repoSlug)/\(String(repeating: "0", count: 40))")
        try files.createDirectory(at: stale, withIntermediateDirectories: true)
        try Data(repeating: 0xAB, count: 4_096).write(to: stale.appendingPathComponent("old.bin"))

        let prune = try await fixture.run(["prune"])
        #expect(prune.exitCode == 0)
        let receipt = try JSONDecoder().decode(ModelPruneReceipt.self, from: Data(prune.stdout.utf8))
        #expect(receipt.removedDirectories.count == 1)
        #expect(receipt.removedDirectories.first?.hasSuffix(String(repeating: "0", count: 40)) == true)
        #expect(receipt.freedBytes >= 4_096)
        #expect(!files.fileExists(atPath: stale.path))
        #expect(files.fileExists(atPath: ready.path))

        let status = try await fixture.run(["status"])
        #expect(status.exitCode == 0)
        let document = try #require(
            try JSONSerialization.jsonObject(with: Data(status.stdout.utf8)) as? [String: Any]
        )
        let cachedModels = try #require(document["cachedModels"] as? [String])
        #expect(cachedModels.contains(ModelManifest.embeddingGemma2TextModelID))
        #expect(cachedModels == cachedModels.sorted())
    }

    @Test("S-12: prune reports a revision lock failure and leaves the cache intact")
    func pruneReportsCacheLockFailure() async throws {
        let fixture = try await CommandFixture()
        defer { fixture.remove() }
        let files = FileManager.default
        let revision = fixture.cacheRoot.appendingPathComponent("retired/stale", isDirectory: true)
        let weights = revision.appendingPathComponent("weights.bin")
        try files.createDirectory(at: revision, withIntermediateDirectories: true)
        try Data("stale data".utf8).write(to: weights)
        let lock = revisionLockURL(revision)
        try files.createDirectory(at: lock, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: lock) }

        let result = try await fixture.run(["prune"])

        #expect(result.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
        #expect(try result.errorCode() == "model_cache_locked")
        #expect(try Data(contentsOf: weights) == Data("stale data".utf8))
    }
}

private struct CommandFixture {
    let home: URL
    let cacheRoot: URL
    private let executable: URL

    init() async throws {
        let cobble = try await TestCLI.buildIfMissing()
        executable = cobble.deletingLastPathComponent().appendingPathComponent(MLRuntimePaths.executableName)
        try #require(FileManager.default.isExecutableFile(atPath: executable.path), "cobble-ml is not built")
        home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("cbl-ml-\(UUID().uuidString.prefix(8))", isDirectory: true)
        cacheRoot = home.appendingPathComponent("Library/Caches/Cobblesmith/models", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: home) }

    /// Runs cobble-ml with this fixture as its home; input is what the caller pipes to stdin.
    func run(_ arguments: [String], input: String = "") async throws -> TestProcessOutput {
        let inputFile = home.appendingPathComponent("stdin-\(UUID().uuidString.prefix(8)).json")
        try Data(input.utf8).write(to: inputFile)
        defer { try? FileManager.default.removeItem(at: inputFile) }
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        return try await TestProcess.run(
            executable: executable, arguments: arguments, environment: environment,
            standardInput: try FileHandle(forReadingFrom: inputFile)
        )
    }
}

private extension TestProcessOutput {
    func errorCode() throws -> String? {
        let document = try JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any]
        return (document?["error"] as? [String: Any])?["code"] as? String
    }
}
