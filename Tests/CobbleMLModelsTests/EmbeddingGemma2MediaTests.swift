@testable import CobbleMLRuntime
import CoreML
import Foundation
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("EmbeddingGemma 2 GPU Audio and Vision Media Encoders")
struct EmbeddingGemma2MediaTests {
    @Test(arguments: [(0.25, [4_000]), (20.25, [160_000, 160_000]), (10.5, [160_000, 8_000])])
    func streamedPCMWindows(duration: Double, counts: [Int]) async throws {
        let directory = try AudioFixtureBuilder.makeTempDirectory(prefix: "media-windows")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("recording.wav")
        try AudioFixtureBuilder.writeSineWAV(to: url, durationSeconds: duration, sampleRate: 16_000, channels: 1)
        let windows = try await EmbeddingGemma2Audio.mapWindows(contentsOf: url) { $0.count }
        #expect(windows == counts)
    }

    @Test func cancelledConsumerStopsBeforeTheNextWindow() async throws {
        let directory = try AudioFixtureBuilder.makeTempDirectory(prefix: "media-cancel")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("stereo.wav")
        try AudioFixtureBuilder.writeSineWAV(to: url, durationSeconds: 12)
        let task = Task {
            try await EmbeddingGemma2Audio.mapWindows(contentsOf: url) { samples in
                #expect(samples.count == 160_000)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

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
