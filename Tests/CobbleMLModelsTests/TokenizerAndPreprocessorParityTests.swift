@testable import CobbleMLRuntime
import Foundation
import ImageIO
import Testing

@Suite("Model tokenizer and upright image parity")
struct TokenizerAndPreprocessorParityTests {
    private static let cachedVocabulary = ModelManifest.sigLIP2Base256.modelDirectory(in: ModelCacheManager().cacheRoot)
        .appendingPathComponent("tokenizer.json")

    @Test(.enabled(if: FileManager.default.fileExists(atPath: cachedVocabulary.path)))
    func pinnedSiglipVocabularyPreservesHighIDs() throws {
        let tokenizer = try SigLIP2Tokenizer(tokenizerJsonURL: Self.cachedVocabulary, length: 3)
        #expect(try tokenizer.encode("神神") == [235877, 253380, 1])
        #expect(try tokenizer.encode(String(repeating: "\t", count: 31)) == [255998, 1, 0])
    }

    @Test func siglipPreservesByteDistinctTokensAndRejectsOverlength() throws {
        let data = Data(#"""
        {"model":{"vocab":{"<pad>":0,"<bos>":1,"<eos>":2,"a":4,"神":255998,"神":255999},"merges":[]}}
        """#.utf8)
        let tokenizer = try SigLIP2Tokenizer(data: data, length: 5)
        #expect(try tokenizer.encode("A神神") == [4, 255998, 255999, 2, 0])
        #expect(throws: (any Error).self) { try tokenizer.encode("aaaaa") }
    }
}

extension TokenizerAndPreprocessorParityTests {
    @Test func rotatedMetadataMatchesPixelsUsedByBothTowers() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try #require(CGContext(data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 32,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        let output = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.tiff" as CFString, 1, nil))
        let rotated = [kCGImagePropertyOrientation: 6] as CFDictionary
        CGImageDestinationAddImage(output, try #require(context.makeImage()), rotated)
        try #require(CGImageDestinationFinalize(output))
        let size = try UprightImageLoader.orientedPixelSize(at: url)
        #expect(size.width == 4 && size.height == 8)
        let decisionImage = try D3ImagePreprocessor.loadImage(at: url)
        let siglip = try SigLIP2CoreMLTowerLoader.decodeImage(at: url.path)
        for image in [decisionImage, siglip, try UprightImageLoader.decode(Data(contentsOf: url))] {
            #expect(image.width == size.width && image.height == size.height)
        }
        let vision = D3ConfigReader(object: ["patch_size": 1, "merge_size": 1, "temporal_patch_size": 1,
                                             "hidden_size": 8, "num_heads": 1, "num_position_embeddings": 32])
        let geometry = try D3VisionGeometry(vision: vision, image: D3ConfigReader(object: ["min_pixels": 1]))
        let patches = try D3ImagePreprocessor.patches(from: decisionImage, geometry: geometry)
        #expect(patches.gridWidth == 4 && patches.gridHeight == 8)
        #expect(Array(patches.rows.prefix(3)) == [1, -1, -1])
        let config = SigLIP2Config(modelId: "fixture", imageSize: 1, imageMean: [0.5, 0.5, 0.5],
                                   imageStd: [0.5, 0.5, 0.5], textLength: 64, logitScale: 1, logitBias: 0,
                                   embeddingDim: 3, precision: "fp16")
        #expect(try SigLIP2ImagePreprocessor.pixels(from: siglip, config: config) == [1, -1, -1])
        try Data([0, 1]).write(to: url)
        #expect(throws: (any Error).self) { try UprightImageLoader.orientedPixelSize(at: url) }
    }

    @Test func decisionTokenizerPreservesMergesAndAddedTokens() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let json = #"""
        {"added_tokens":[{"content":"<image>","id":99}],
         "model":{"type":"BPE","vocab":{"h":10,"i":11,"hi":12},"merges":[["h","i"]]}}
        """#
        try Data(json.utf8).write(to: url)
        #expect(try D3Tokenizer(tokenizerJSONURL: url).encode("hi<image>hi") == [12, 99, 12])
    }
}
