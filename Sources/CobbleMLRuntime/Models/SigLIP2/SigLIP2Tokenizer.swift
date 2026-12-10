// Adapted from FluidInference/FluidUse v0.4.0 (Apache-2.0), Sources/FluidUse/SigLIP2.
import Foundation

/// Gemma BPE tokenizer as used by SigLIP 2's text encoder: spaces become `▁`, ranked merges over Unicode scalars,
/// UTF-8 byte fallback for scalars outside the vocabulary, `<eos>` appended, `<pad>` to a fixed length.
/// Text is lowercased first, matching SigLIP 2's training.
final class SigLIP2Tokenizer: Sendable {
    private let length: Int
    private let tokenizer: EmbeddingGemma2Tokenizer

    convenience init(tokenizerJsonURL: URL, length: Int = 64) throws {
        try self.init(data: Data(contentsOf: tokenizerJsonURL), length: length)
    }

    init(data: Data, length: Int = 64) throws {
        self.length = length
        do {
            tokenizer = try EmbeddingGemma2Tokenizer(data: data)
        } catch {
            throw SigLIP2Failure.invalidAsset("tokenizer.json is not a valid Gemma BPE tokenizer")
        }
    }

    func encode(_ text: String) throws -> [Int32] {
        var ids = tokenizer.tokenize(text.lowercased())
        ids.append(tokenizer.eosId)
        guard ids.count <= length else {
            throw SigLIP2Failure.invalidInput("a label needs \(ids.count) tokens; the text encoder takes \(length)")
        }
        ids.append(contentsOf: repeatElement(tokenizer.padId, count: length - ids.count))
        return ids
    }
}
