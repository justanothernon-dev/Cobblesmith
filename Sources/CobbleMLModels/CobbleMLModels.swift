import Foundation
import SmithCore

public enum CobbleMLModels {}

public enum ModelFamily: String, Codable, Sendable, CaseIterable {
    case embeddings
    case asr
    case tts
    case siglip2
    case d3Mini = "d3-mini"
}

public struct ModelAssetDescriptor: Codable, Sendable, Equatable {
    public let relativePath: String
    public let sha256: String

    public init(relativePath: String, sha256: String) {
        self.relativePath = relativePath
        self.sha256 = sha256
    }
}

public struct ModelBundleDescriptor: Codable, Sendable, Equatable {
    public let id: String
    public let family: ModelFamily
    public let repository: String
    public let repoSlug: String
    public let revision: String
    public let remoteSubdirectory: String?
    public let mlpackages: [String]
    public let assets: [ModelAssetDescriptor]

    public init(
        id: String,
        family: ModelFamily,
        repository: String,
        repoSlug: String,
        revision: String,
        remoteSubdirectory: String? = nil,
        mlpackages: [String],
        assets: [ModelAssetDescriptor]
    ) {
        self.id = id
        self.family = family
        self.repository = repository
        self.repoSlug = repoSlug
        self.revision = revision
        self.remoteSubdirectory = remoteSubdirectory
        self.mlpackages = mlpackages
        self.assets = assets
    }
}

public enum ModelManifest {
    public static var allBundles: [ModelBundleDescriptor] { [] }
    public static var embeddingGemma2TextModelID: String { "embeddinggemma-2-coreml-unimplemented" }

    public static func bundles(for family: ModelFamily) -> [ModelBundleDescriptor] {
        _ = family
        return []
    }

    public static func isReferenced(repoSlug: String, revision: String) -> Bool {
        _ = (repoSlug, revision)
        return false
    }
}

public struct ModelWarmReceipt: Codable, Sendable, Equatable {
    public let warmedFamilies: [ModelFamily]
    public let compiledBundles: [String]
    public let cacheRoot: String

    public init(warmedFamilies: [ModelFamily], compiledBundles: [String], cacheRoot: String) {
        self.warmedFamilies = warmedFamilies
        self.compiledBundles = compiledBundles
        self.cacheRoot = cacheRoot
    }
}

public struct ModelPruneReceipt: Codable, Sendable, Equatable {
    public let removedDirectories: [String]
    public let freedBytes: Int64

    public init(removedDirectories: [String], freedBytes: Int64) {
        self.removedDirectories = removedDirectories
        self.freedBytes = freedBytes
    }
}

public struct ModelCacheManager: Sendable {
    public typealias Downloader = @Sendable (_ url: URL) async throws -> Data
    public typealias Compiler = @Sendable (_ mlpackageURL: URL, _ destinationDirectory: URL) async throws -> URL
    public typealias Verifier = @Sendable (_ compiledModelURL: URL) async throws -> Void
    public typealias ExternalWarmer = @Sendable (_ family: ModelFamily, _ offline: Bool) async throws -> Void

    public let cacheRoot: URL
    public let ttsCompiled: Bool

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
        self.ttsCompiled = ttsCompiled
        _ = (bundles, downloader, compiler, verifier, externalWarmer)
    }

    public static func defaultFamilies(ttsCompiled: Bool) -> [ModelFamily] {
        _ = ttsCompiled
        return []
    }

    public func warm(families: [ModelFamily]? = nil, offline: Bool = false) async throws -> ModelWarmReceipt {
        _ = (families, offline)
        throw SmithError(code: "not_implemented", message: "ModelCacheManager.warm pending Slice 2")
    }

    public func prune() throws -> ModelPruneReceipt {
        throw SmithError(code: "not_implemented", message: "ModelCacheManager.prune pending Slice 2")
    }
}

public struct EmbeddedTextBatch: Codable, Sendable, Equatable {
    public let modelID: String
    public let vectors: [[Float]]
    public let promptTokens: Int
    public let windowed: Bool

    public init(modelID: String, vectors: [[Float]], promptTokens: Int, windowed: Bool = false) {
        self.modelID = modelID
        self.vectors = vectors
        self.promptTokens = promptTokens
        self.windowed = windowed
    }
}

public protocol TextEmbeddingBackend: Sendable {
    var modelID: String { get }
    func embed(texts: [String]) async throws -> EmbeddedTextBatch
}

public final class TextEmbeddingService: Sendable {
    public init(loader: @escaping @Sendable () async throws -> any TextEmbeddingBackend) {
        _ = loader
    }

    public func embed(texts: [String]) async throws -> EmbeddedTextBatch {
        _ = texts
        throw SmithError(code: "not_implemented", message: "TextEmbeddingService.embed pending Slice 2")
    }
}
