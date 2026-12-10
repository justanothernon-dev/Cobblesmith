import CobbleMLRuntime
import CoreML
import Foundation
import SmithMLContract
import Testing

@Suite("EmbeddingGemma 2 GPU Audio and Vision Media Encoders")
struct EmbeddingGemma2MediaTests {
    @Test("Audio and Vision encoders default to .cpuAndGPU and manifest keeps them out of default warm")
    func gpuPlacementAndOptInManifestProvenance() {
        #expect(EmbeddingGemma2Audio.defaultComputeUnits == .cpuAndGPU)
        #expect(EmbeddingGemma2Vision.defaultComputeUnits == .cpuAndGPU)

        #expect(ModelManifest.bundles(for: .embeddings) == [ModelManifest.embeddingGemma2Text])
        #expect(ModelManifest.isReferenced(
            repoSlug: "embeddinggemma-2-coreml",
            revision: "c0fefd0ab4c1140ab35fb582ddbe51b4f93205e1"
        ))
        #expect(ModelManifest.isReferenced(
            repoSlug: "embeddinggemma-2-coreml",
            revision: "f9d567d5f36c0a98773cdba26034b8185a353834"
        ))
    }

    @Test("Audio 10 s frame/token geometry, multi-window L2 mean pooling, and Vision 48 px patch sizing")
    func audioWindowMathPoolingAndVisionPatchGrid() throws {
        #expect(EmbeddingGemma2Audio.validFrames(samples: 160_000) == 1_000)
        #expect(EmbeddingGemma2Audio.tokenCount(validFrames: 1_000) == 250)
        #expect(EmbeddingGemma2Audio.validFrames(samples: 100) == 0)
        #expect(EmbeddingGemma2Audio.tokenCount(validFrames: 0) == 0)

        var first = [Float](repeating: 0, count: 768)
        var second = [Float](repeating: 0, count: 768)
        first[0] = 1.0
        second[1] = 1.0
        let pooled = try EmbeddingGemma2Audio.poolWindows([
            .init(start: 0, duration: 10, embedding: first),
            .init(start: 10, duration: 6, embedding: second)
        ])
        let expected = Float(1.0 / 2.0.squareRoot())
        #expect(abs(pooled[0] - expected) < 1e-5)
        #expect(abs(pooled[1] - expected) < 1e-5)

        let resized = EmbeddingGemma2Vision.targetSize(width: 1_600, height: 1_200, budget: .fast)
        #expect(resized.width > 0 && resized.height > 0)
        #expect(resized.width.isMultiple(of: 48))
        #expect(resized.height.isMultiple(of: 48))
        let patches = (resized.width / 16) * (resized.height / 16)
        #expect(patches <= EmbeddingGemma2Vision.Budget.fast.patches)
    }
}
