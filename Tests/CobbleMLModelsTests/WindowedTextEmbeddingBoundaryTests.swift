@testable import CobbleMLRuntime
import Foundation
import Testing

@Suite("Windowed text embedding boundaries")
struct WindowedTextEmbeddingBoundaryTests {
    /// An invented tokenizer with one token per character and no merges, so token counts equal string lengths.
    private static let tokenizerJSON = #"""
    {
      "version": "1.0",
      "model": {
        "type": "BPE",
        "vocab": {
          "<pad>": 0, "<eos>": 1, "<bos>": 2, "<unk>": 3, "▁": 4, "z": 5,
          "t": 6, "i": 7, "l": 8, "e": 9, ":": 10, "x": 11, "|": 12
        },
        "merges": []
      }
    }
    """#

    private func makeTokenizer() throws -> EmbeddingGemma2Tokenizer {
        try EmbeddingGemma2Tokenizer(data: Data(Self.tokenizerJSON.utf8))
    }

    /// Embeds every sequence as a vector holding its length, recording what the model was sent.
    private func embed(_ texts: [String]) async throws -> (EmbeddingGemma2TextBackend.Pooled, [[Int32]]) {
        let recorder = SequenceRecorder()
        let pooled = try await EmbeddingGemma2TextBackend.embed(texts: texts, tokenizer: try makeTokenizer()) {
            recorder.record($0)
            return $0.map { sequence in
                var vector = [Float](repeating: 0, count: 768)
                vector[0] = Float(sequence.count)
                vector[1] = 1
                return vector
            }
        }
        return (pooled, recorder.sequences)
    }

    @Test("512 total tokens run in one pass; 513 total tokens split into two windows")
    func singlePassBoundary() async throws {
        let (fits, fitsSent) = try await embed([String(repeating: "z", count: 510)])
        #expect(fits.windowed == false)
        #expect(fitsSent.map(\.count) == [512])
        #expect(fits.promptTokens == 512)

        let (over, overSent) = try await embed([String(repeating: "z", count: 511)])
        #expect(over.windowed == true)
        #expect(overSent.map(\.count) == [452, 127])
        #expect(overSent.allSatisfy { $0.first == 2 && $0.last == 1 && $0.count <= 512 })
        #expect(over.promptTokens == 513)
    }

    @Test("836 content tokens end exactly on window 2, with no empty third window")
    func exactTwoWindowBoundary() {
        let tokens = (0..<836).map(Int32.init)
        let windows = WindowedTextEmbedder.planWindows(tokens: tokens)
        #expect(windows.map(\.count) == [450, 450])
        #expect(windows[1].first == 386)
        #expect(windows[1].last == 835)
        #expect(WindowedTextEmbedder.planWindows(tokens: tokens + [836]).map(\.count) == [450, 450, 65])
    }

    @Test("Empty input is one empty window, embedded once without windowing")
    func emptyInput() async throws {
        #expect(WindowedTextEmbedder.planWindows(tokens: []) == [[]])
        let pooled = try await WindowedTextEmbedder.embed(tokens: []) { window in
            #expect(window.isEmpty)
            return [3, 4]
        }
        #expect(pooled == .init(vector: [0.6, 0.8], windowCount: 1, windowed: false))
    }

    @Test("A batch with one long text is windowed while its short text keeps a single pass")
    func mixedBatch() async throws {
        let (pooled, sent) = try await embed(["zz", String(repeating: "z", count: 1_000)])
        #expect(pooled.windowed == true)
        #expect(sent.map(\.count) == [4, 452, 452, 2 + 1_000 - 772])
        #expect(pooled.vectors.count == 2)
        #expect(pooled.promptTokens == 4 + 1_002)
        let short = WindowedTextEmbedder.l2Normalized([4, 1] + [Float](repeating: 0, count: 766))
        #expect(pooled.vectors[0] == short)
        let meanLength = Float(452 + 452 + 230) / 3
        let long = WindowedTextEmbedder.l2Normalized([meanLength, 1] + [Float](repeating: 0, count: 766))
        #expect(abs(pooled.vectors[1][0] - long[0]) < 1e-5)
        #expect(abs(pooled.vectors[1][1] - long[1]) < 1e-5)
    }

    @Test("A leading prefix stays on window 0 and is never added to later windows")
    func prefixStaysOnFirstWindow() async throws {
        let tokenizer = try makeTokenizer()
        let prefix = "title: x | text: "
        let prefixTokens = tokenizer.tokenize(prefix)
        let bar = try #require(tokenizer.tokenize("|").first)
        let (pooled, sent) = try await embed([prefix + String(repeating: "z", count: 1_200)])
        #expect(pooled.windowed == true)
        #expect(sent.map(\.count) == [452, 452, 2 + 17 + 1_200 - 772])
        #expect(sent[0].starts(with: [tokenizer.bosId] + prefixTokens))
        for window in sent.dropFirst() {
            #expect(!window.contains(bar))
            #expect(window.first == tokenizer.bosId)
            #expect(window.last == tokenizer.eosId)
        }
    }
}

private final class SequenceRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [[Int32]] = []

    var sequences: [[Int32]] { lock.withLock { recorded } }

    func record(_ sequences: [[Int32]]) {
        lock.withLock { recorded.append(contentsOf: sequences) }
    }
}
