import Foundation
import SmithMLContract

/// One downloaded file of a model, at its path inside the repository and with its expected SHA-256.
public struct ModelAssetDescriptor: Codable, Sendable, Equatable {
    public let relativePath: String
    public let sha256: String

    public init(relativePath: String, sha256: String) {
        self.relativePath = relativePath
        self.sha256 = sha256
    }
}

/// One pinned Hugging Face model snapshot: where it comes from, which revision, and every file it needs.
public struct ModelBundleDescriptor: Codable, Sendable, Equatable {
    /// The model ID callers see, such as `embeddinggemma-2-coreml-70fcf18f`.
    public let id: String
    public let family: ModelFamily
    public let repository: String
    public let repoSlug: String
    public let revision: String
    /// The folder inside the repository that holds this model, when the repository holds several.
    public let remoteSubdirectory: String?
    /// Core ML source packages, each compiled once into a `.mlmodelc` beside it and then removed.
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

public extension ModelBundleDescriptor {
    /// `<cacheRoot>/<repo-slug>/<commit-sha>/`, the directory `prune` keeps or removes as a whole.
    func revisionDirectory(in cacheRoot: URL) -> URL {
        cacheRoot
            .appendingPathComponent(repoSlug, isDirectory: true)
            .appendingPathComponent(revision, isDirectory: true)
    }

    /// Where this model's files live: the revision directory, or its `remoteSubdirectory` inside it.
    func modelDirectory(in cacheRoot: URL) -> URL {
        let revisionDirectory = revisionDirectory(in: cacheRoot)
        guard let remoteSubdirectory else { return revisionDirectory }
        return revisionDirectory.appendingPathComponent(remoteSubdirectory, isDirectory: true)
    }

    /// The pinned download URL of one asset.
    func remoteURL(for asset: ModelAssetDescriptor) -> URL? {
        let path = [remoteSubdirectory, asset.relativePath].compactMap { $0 }.joined(separator: "/")
        let escaped = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        return URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(escaped)")
    }

    /// Files that stay on disk next to the compiled models, such as tokenizers and embedding tables.
    var looseAssets: [ModelAssetDescriptor] {
        assets.filter { asset in !mlpackages.contains { asset.relativePath.hasPrefix($0 + "/") } }
    }

    /// The files that make up one source package.
    func assets(inPackage package: String) -> [ModelAssetDescriptor] {
        assets.filter { $0.relativePath.hasPrefix(package + "/") }
    }

    /// `Name.mlpackage` compiles to `Name.mlmodelc`.
    static func compiledName(forPackage package: String) -> String {
        (package as NSString).deletingPathExtension + ".mlmodelc"
    }
}

/// The Core ML models this build runs, pinned to exact Hugging Face commits and file digests. Repositories,
/// revisions, and SHA-256 values come from FluidInference/FluidUse v0.4.0 (Apache-2.0).
public enum ModelManifest {
    /// EmbeddingGemma 2 Text: 768-d text embeddings on the Neural Engine.
    public static let embeddingGemma2Text = ModelBundleDescriptor(
        id: "embeddinggemma-2-coreml-70fcf18f",
        family: .embeddings,
        repository: "FluidInference/embeddinggemma-2-coreml",
        repoSlug: "embeddinggemma-2-coreml",
        revision: "70fcf18f32c8cffc173fea982d5652d0bd1de8ea",
        mlpackages: ["EmbeddingGemma2Text.mlpackage"],
        assets: embeddingGemma2TextAssets
    )

    /// SigLIP 2 Base-256: image and text towers for zero-shot photo label scoring.
    public static let sigLIP2Base256 = ModelBundleDescriptor(
        id: "siglip2-base-patch16-256-coreml-524a5a7d",
        family: .siglip2,
        repository: "FluidInference/siglip2-base-patch16-256-coreml",
        repoSlug: "siglip2-base-patch16-256-coreml",
        revision: "524a5a7d666f23002853831915cf1cc13734f73f",
        mlpackages: [
            "siglip2-base-patch16-256-image-fp16.mlpackage",
            "siglip2-base-patch16-256-text-fp16.mlpackage"
        ],
        assets: sigLIP2Base256Assets
    )

    /// Decision 3.0 mini: three text buckets and three vision buckets, each loaded only when needed.
    public static let decision3Mini = ModelBundleDescriptor(
        id: "d3-mini-coreml-31d0a53b",
        family: .d3Mini,
        repository: "FluidInference/d3-coreml",
        repoSlug: "d3-coreml",
        revision: "31d0a53b53fcabba866acd261bb9209280098509",
        remoteSubdirectory: "mini",
        mlpackages: [
            "d3_E256.mlpackage",
            "d3_E640.mlpackage",
            "d3_E1536.mlpackage",
            "vision_P320.mlpackage",
            "vision_P1536.mlpackage",
            "vision_P3072.mlpackage"
        ],
        assets: decision3MiniAssets
    )

    /// EmbeddingGemma 2 Audio: 10 s windows of 16 kHz audio to tokens the text model embeds, on the GPU.
    public static let embeddingGemma2Audio = ModelBundleDescriptor(
        id: "embeddinggemma-2-audio-coreml-" + EmbeddingGemma2MediaRevisions.audioRevision.prefix(8),
        family: .embeddingsMedia,
        repository: "FluidInference/embeddinggemma-2-coreml",
        repoSlug: "embeddinggemma-2-coreml",
        revision: EmbeddingGemma2MediaRevisions.audioRevision,
        mlpackages: ["EmbeddingGemma2Audio.mlpackage"],
        assets: embeddingGemma2AudioAssets
    )

    /// EmbeddingGemma 2 Vision: images to pooled tokens the text model embeds, on the GPU.
    public static let embeddingGemma2Vision = ModelBundleDescriptor(
        id: "embeddinggemma-2-vision-coreml-" + EmbeddingGemma2MediaRevisions.visionRevision.prefix(8),
        family: .embeddingsMedia,
        repository: "FluidInference/embeddinggemma-2-coreml",
        repoSlug: "embeddinggemma-2-coreml",
        revision: EmbeddingGemma2MediaRevisions.visionRevision,
        mlpackages: ["EmbeddingGemma2Vision.mlpackage"],
        assets: embeddingGemma2VisionAssets
    )

    public static var allBundles: [ModelBundleDescriptor] {
        [embeddingGemma2Text, sigLIP2Base256, decision3Mini, embeddingGemma2Audio, embeddingGemma2Vision]
    }

    /// The model ID embeddings are served and stored under; it changes whenever the pinned revision does.
    public static var embeddingGemma2TextModelID: String { embeddingGemma2Text.id }

    public static func bundles(for family: ModelFamily) -> [ModelBundleDescriptor] {
        allBundles.filter { $0.family == family }
    }

    /// Whether this build still uses the revision cached at `<repo-slug>/<commit-sha>/`.
    public static func isReferenced(repoSlug: String, revision: String) -> Bool {
        allBundles.contains { $0.repoSlug == repoSlug && $0.revision == revision }
    }

    private static func file(_ path: String, _ sha256: String) -> ModelAssetDescriptor {
        ModelAssetDescriptor(relativePath: path, sha256: sha256)
    }

    /// The three files every Core ML source package holds.
    private static func package(
        _ name: String, manifest: String, model: String, weights: String
    ) -> [ModelAssetDescriptor] {
        [
            file("\(name)/Manifest.json", manifest),
            file("\(name)/Data/com.apple.CoreML/model.mlmodel", model),
            file("\(name)/Data/com.apple.CoreML/weights/weight.bin", weights)
        ]
    }

    private static let embeddingGemma2TextAssets: [ModelAssetDescriptor] = [
        file("config.json", "4ff891a28a5d55562b55ff3aa4ef362968d378629f9453f337cb70a9e1b45f61"),
        file("tokenizer.json", "4d777ef5bdc1aa36227abdfb77c3e49e7b9c892d16e1b6bda41c393504828be4"),
        file("embeddings.bf16", "56ebbdbfd706c827f3fae1d97aa39135c7ddc0f1e6d9b12f8565f84bbfbda877")
    ] + package(
        "EmbeddingGemma2Text.mlpackage",
        manifest: "83eace80b69b46f8415af620ba1b40d7c490d00f7c00ba9dedd2e29da6e9ac19",
        model: "0df9aca02807cf490db6d4f1c68607a8c7f486ad23b376d1968fd3be5eb14677",
        weights: "75b97ab036ca87eae60560c4034a63d604201498dc4b6f6971dd0b1e4558d61f"
    )

    private static let embeddingGemma2AudioAssets: [ModelAssetDescriptor] = package(
        "EmbeddingGemma2Audio.mlpackage",
        manifest: "65c8e9811516e7916a3d742261c7d5a02d4e43c113b437330ce86f98b3da3514",
        model: "d40896e5c88d62b02d15cc975f27e254c28a5774a1702e09bf5483071623548d",
        weights: "41d7b552caabe376e377dcbe1c8c5f9879853bc4f384a161bb1f886f19e84b56"
    )

    private static let embeddingGemma2VisionAssets: [ModelAssetDescriptor] = [
        file("position_embeddings.f16", "17de9480acc23638c0634a97ed89e51ed664433256d7d6f109587dcd91c79124")
    ] + package(
        "EmbeddingGemma2Vision.mlpackage",
        manifest: "376afe7b51608637312cd15a0a89b1d7863f9779502aaf5f12fa6b14c4272d8d",
        model: "0085b5e04a13d000fe5969adeaa13d897f5a3cb7be60c76c8685c023747f89ef",
        weights: "5b5b6dd8d80aa438bf91ba143fbe90d56a2e25bfcf685a56b990aad71cf75232"
    )

    private static let sigLIP2Base256Assets: [ModelAssetDescriptor] = [
        file("config.json", "b5d7aaa84399aaa277f9cc00c6c401edc05d535f47f4feb1880e0e4ed2a1a8d4"),
        file("tokenizer_config.json", "9c8a03337138d3b5509e4c032f6863e769b7448750718372c907407d67f6a91b"),
        file("tokenizer.json", "caefd63119539a63be2d55ef3e05023fbb793948c4bda5bc0c366b42a382f903")
    ] + package(
        "siglip2-base-patch16-256-image-fp16.mlpackage",
        manifest: "964a40aa63c2d201a30f0aeab68aef8abc95c854a34f4cae533051cd99996e72",
        model: "702fdc0b557984e16e4bbcce4eec3568f08a7459bd3c27c770a487823bda808b",
        weights: "da086438b60ada3566f8c91bd8a632462f28d344186e7f60cb5abd223d2e99a8"
    ) + package(
        "siglip2-base-patch16-256-text-fp16.mlpackage",
        manifest: "a5dfacf23259261d32c5af26c5cfe4c41a44f0584739b2ef10e70c7f11c2a620",
        model: "69fce0f538fbe78c45b953e1cc396fb912d701c6f985ac825bdec92833aca452",
        weights: "9a52dd8222973b6b4cdf55983689bb2fa18a27fcd20b83f8d8fb89de544530b5"
    )

    private static let decision3MiniAssets: [ModelAssetDescriptor] = [
        file("coreml_config.json", "f86fd46a2e019a1bb07bd8eb8885f1be7efadae994343f0dda2e652329ee4dc0"),
        file("embeddings.f16", "e41907b18d12ac35458d4df8606a51d59a58c0de0220383a6c3e5703ab4e0b08"),
        file("pos_embed.f32", "c860a47dbf5b7bf54636c5620d1de7103a5c1187b2e36e0e5cb2267bc7b9da11"),
        file("readout.f32", "7b4e0c71e8cb3a7087861491588272cbf5a7d398cdb5fea410d4e2d5ae0cd943"),
        file("tokenizer.json", "5f9e4d4901a92b997e463c1f46055088b6cca5ca61a6522d1b9f64c4bb81cb42")
    ] + package(
        "d3_E1536.mlpackage",
        manifest: "a666dc006448d84d3a47040fba65d8ed7d5b677f36e70bfc8ad84812dfee1088",
        model: "7ef11f9d9059ae672cfdcb86445ffc28bb0a40433d74d2ab59f04c14f35e43e1",
        weights: "6258df13e630f9311833fa21ff921e973f1c8c0225bef9878a4b344ceb3fbae1"
    ) + package(
        "d3_E256.mlpackage",
        manifest: "f56d1126f9803f21e15ee189a45baa4926601024fe982277ad1c8fd3ed2e89c9",
        model: "087c2d2717a302240bf5c6d8f2dc4710d360598e6f84e5602160a7a6d24ad141",
        weights: "0c3dcffd1486a75836a6830d3537a3215beae02f20902c956a20e130f25861c0"
    ) + package(
        "d3_E640.mlpackage",
        manifest: "9bc936251cf9698699f1fed01c8bb2d9e9adc950ea63e45866ad2d39bba85ccb",
        model: "61c8e64e6d12fe92848e58bf1656fe2596fb4f08b60efa38c8402eb7ba0fc2c0",
        weights: "786564af8f1c8763bf1dfa24f5bbb5e77952fc3197794405a3f59edd4e9d4f13"
    ) + package(
        "vision_P1536.mlpackage",
        manifest: "e212c960a16a3d7feea557eff2d3cb67b5f08d6d5edc312240c227cce5bcece6",
        model: "5f7fd6703f695e82a00c00fffd0ab5c1bc7105692ed91add863051cabdb0ba94",
        weights: "b022b2e91b22c8b37a51128ca498d136f577f971bcbf4a91ce5694b1e407e0a8"
    ) + package(
        "vision_P3072.mlpackage",
        manifest: "26415cebcde61612770372bb76ab4c56641fb7e97e3e37e651910cb669fac249",
        model: "cb25d5c5728301e8e91bab38bf482defc02d0cc4cf14b58e191ffd33fc80212b",
        weights: "b022b2e91b22c8b37a51128ca498d136f577f971bcbf4a91ce5694b1e407e0a8"
    ) + package(
        "vision_P320.mlpackage",
        manifest: "3f27fb96eb7e8632182820c5ee45523b7b6ac0abd46aad1464e1b15121dc5566",
        model: "35592ddff585aa1dad7aeb2c3ddd8a87018189a6599e550ae3ad0458e6b2f14c",
        weights: "b022b2e91b22c8b37a51128ca498d136f577f971bcbf4a91ce5694b1e407e0a8"
    )
}
