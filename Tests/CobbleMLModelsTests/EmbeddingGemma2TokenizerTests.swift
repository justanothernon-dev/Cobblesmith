@testable import CobbleMLRuntime
import Foundation
import SmithCore
import Testing

@Suite("EmbeddingGemma 2 tokenizer")
struct EmbeddingGemma2TokenizerTests {
    /// A tiny invented Gemma-style tokenizer: ranked merges, two byte-fallback tokens, a precomposed and a
    /// decomposed accent that are canonically equal, one token written as a surrogate-pair escape, and a
    /// vocabulary entry spelled like the "merges" key.
    private static let tokenizerJSON = #"""
    {
      "version": "1.0",
      "model": {
        "type": "BPE",
        "vocab": {
          "<pad>": 0, "<eos>": 1, "<bos>": 2, "<unk>": 3, "▁": 4,
          "a": 5, "b": 6, "ab": 7, "c": 8, "abc": 9, "▁a": 10,
          "<0xC3>": 20, "<0xB1>": 21,
          "é": 30, "e": 31, "́": 32, "😀": 33, "\"": 34, ":": 35, "merges": 36
        },
        "merges": [["a", "b"], ["ab", "c"], ["▁", "a"]]
      }
    }
    """#

    private func makeTokenizer() throws -> EmbeddingGemma2Tokenizer {
        try EmbeddingGemma2Tokenizer(data: Data(Self.tokenizerJSON.utf8))
    }

    @Test("Text is wrapped in <bos> and <eos> and merged lowest rank first")
    func encodesWithRankedMerges() throws {
        let tokenizer = try makeTokenizer()
        #expect(tokenizer.bosId == 2)
        #expect(tokenizer.eosId == 1)
        #expect(tokenizer.padId == 0)
        #expect(tokenizer.encode("abc", maxLength: 512) == [2, 9, 1])
        // "a"+"b" outranks "▁"+"a", so the space stays its own token.
        #expect(tokenizer.tokenize("ab ab") == [7, 4, 7])
        #expect(tokenizer.tokenize(" a c") == [10, 4, 8])
        #expect(tokenizer.encode("", maxLength: 512) == [2, 1])
    }

    @Test("The caller's exact string is tokenized, with nothing added in front")
    func tokenizesTheExactCallerString() throws {
        let tokenizer = try makeTokenizer()
        #expect(tokenizer.tokenize("a: \"b\"") == [5, 35, 4, 34, 6, 34])
        #expect(tokenizer.encode("a: b", maxLength: 512).count == tokenizer.tokenize("a: b").count + 2)
    }

    @Test("Longer text keeps its first maxLength - 2 tokens")
    func truncatesToMaxLength() throws {
        let tokenizer = try makeTokenizer()
        let encoded = tokenizer.encode(String(repeating: "c", count: 40), maxLength: 6)
        #expect(encoded == [2, 8, 8, 8, 8, 1])
    }

    @Test("Scalars outside the vocabulary fall back to their UTF-8 byte tokens")
    func fallsBackToByteTokens() throws {
        let tokenizer = try makeTokenizer()
        // U+00F1 is 0xC3 0xB1 in UTF-8; "z" has no byte token here, so it maps to <unk>.
        #expect(tokenizer.tokenize("\u{F1}") == [20, 21])
        #expect(tokenizer.tokenize("z") == [3])
    }

    @Test("Canonically equal strings keep distinct tokens, and escaped surrogate pairs decode")
    func keepsByteExactTokens() throws {
        let tokenizer = try makeTokenizer()
        #expect(tokenizer.tokenize("\u{E9}") == [30])
        #expect(tokenizer.tokenize("e\u{301}") == [31, 32])
        #expect(tokenizer.tokenize("\u{1F600}") == [33])
    }

    @Test("A vocabulary entry spelled like a tokenizer key does not derail parsing")
    func readsMergesAfterAVocabularyEntryNamedMerges() throws {
        // The fixture's vocabulary holds a "merges" token ahead of the real merges list.
        let tokenizer = try makeTokenizer()
        #expect(tokenizer.tokenize("ab") == [7])
        #expect(tokenizer.tokenize("abc") == [9])
    }

    @Test("A file that is not a Gemma BPE tokenizer is rejected with a typed error")
    func rejectsForeignTokenizerFiles() {
        for document in [#"{"version":"1.0"}"#, #"{"model":{"vocab":{"a":1},"merges":[]}}"#, "not json"] {
            let error = #expect(throws: SmithError.self) {
                _ = try EmbeddingGemma2Tokenizer(data: Data(document.utf8))
            }
            #expect(error?.code == "model_asset_invalid")
        }
    }
}
