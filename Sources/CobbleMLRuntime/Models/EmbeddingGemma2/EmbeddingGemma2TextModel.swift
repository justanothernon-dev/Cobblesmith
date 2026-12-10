// Adapted from FluidInference/FluidUse v0.4.0 (Apache-2.0), Sources/FluidUse/EmbeddingGemma2.
@preconcurrency import CoreML
import Foundation
import SmithCore

/// EmbeddingGemma 2 text embeddings on Core ML. The compiled model holds fixed-shape functions sharing one
/// set of weights, so each stays on the Neural Engine: `embed_<S>` for one text of up to S tokens, and
/// `pack_256`, which runs up to eight short texts in one 256-token sequence (block-diagonal attention,
/// positions restarting per text). The 262k-row token table is read from a memory-mapped bf16 file instead of
/// living in the model. Output: one 768-d vector per text.
final class EmbeddingGemma2TextModel: Sendable {
    static let lengths = [32, 48, 64, 128, 256, 512]
    static let maxLength = 512
    static let hiddenSize = 512
    static let dimension = 768
    static let packLength = 256
    static let packSlots = 8
    /// Model calls of one batch that may run at once; Core ML's async prediction is thread-safe.
    static let maxInFlight = 8
    static let compiledName = "EmbeddingGemma2Text.mlmodelc"

    /// One model call: several short texts packed together, or one longer text on its own.
    struct Job: Sendable, Equatable {
        let indices: [Int]
        let packed: Bool
    }

    private static let scaledBF16Table: [Float16] = {
        let scale = Float(hiddenSize).squareRoot()
        return (0...Int(UInt16.max)).map { bits in
            Float16(Float(bitPattern: UInt32(bits) << 16) * scale)
        }
    }()

    let tokenizer: EmbeddingGemma2Tokenizer
    private let models: [Int: MLModel]
    private let packModel: MLModel
    private let table: Data

    private init(tokenizer: EmbeddingGemma2Tokenizer, models: [Int: MLModel], packModel: MLModel, table: Data) {
        self.tokenizer = tokenizer
        self.models = models
        self.packModel = packModel
        self.table = table
    }

    /// Loads `EmbeddingGemma2Text.mlmodelc`, `embeddings.bf16`, and `tokenizer.json` from `directory`.
    static func load(
        from directory: URL, computeUnits: MLComputeUnits = .cpuAndNeuralEngine
    ) async throws -> EmbeddingGemma2TextModel {
        let modelURL = directory.appendingPathComponent(compiledName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw invalidAsset("\(compiledName) is missing from \(directory.path)")
        }
        let tableURL = directory.appendingPathComponent("embeddings.bf16")
        guard let table = try? Data(contentsOf: tableURL, options: .alwaysMapped),
              !table.isEmpty, table.count.isMultiple(of: hiddenSize * 2) else {
            throw invalidAsset("embeddings.bf16 is missing or malformed in \(directory.path)")
        }
        let tokenizer = try EmbeddingGemma2Tokenizer(
            tokenizerJSONURL: directory.appendingPathComponent("tokenizer.json")
        )
        func function(_ name: String) async throws -> MLModel {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = computeUnits
            configuration.functionName = name
            do {
                return try await MLModel.load(contentsOf: modelURL, configuration: configuration)
            } catch {
                throw SmithError(
                    code: "model_load_failed",
                    message: "Could not load EmbeddingGemma 2 Text (\(name)): \(error.localizedDescription)",
                    exitCode: .runtimeOrUncertainFailure,
                    remediation: "Run cobble ml warm --models embeddings to rebuild the model cache."
                )
            }
        }
        var models: [Int: MLModel] = [:]
        for length in lengths { models[length] = try await function("embed_\(length)") }
        return EmbeddingGemma2TextModel(
            tokenizer: tokenizer, models: models, packModel: try await function("pack_256"), table: table
        )
    }

    /// One vector per token sequence, in order. Each sequence holds at most `maxLength` ids.
    func embed(tokenized: [[Int32]]) async throws -> [[Float]] {
        var jobs = Self.plan(tokenCounts: tokenized.map(\.count)).makeIterator()
        return try await withThrowingTaskGroup(of: [(Int, [Float])].self) { group in
            var result = [[Float]](repeating: [], count: tokenized.count)
            for _ in 0..<Self.maxInFlight {
                guard let job = jobs.next() else { break }
                group.addTask { try await self.run(job, tokenized: tokenized) }
            }
            for try await pairs in group {
                for (index, vector) in pairs { result[index] = vector }
                if let job = jobs.next() {
                    group.addTask { try await self.run(job, tokenized: tokenized) }
                }
            }
            return result
        }
    }

    private func run(_ job: Job, tokenized: [[Int32]]) async throws -> [(Int, [Float])] {
        do {
            if job.packed {
                return Array(zip(job.indices, try await embedPacked(job.indices.map { tokenized[$0] })))
            }
            return try await job.indices.asyncMap { ($0, try await self.embedSingle(tokenized[$0])) }
        } catch let error as SmithError {
            throw error
        } catch {
            throw Self.predictionFailed(error.localizedDescription)
        }
    }

    /// One `pack_256` call for up to eight token sequences that fit in 256 tokens together.
    private func embedPacked(_ sequences: [[Int32]]) async throws -> [[Float]] {
        let length = Self.packLength
        let embeds = try Self.array([1, length, Self.hiddenSize])
        let bias = try Self.array([1, 1, length, length])
        let positions = try Self.array([length, 1])
        let pool = try Self.array([Self.packSlots, length])
        let embedPointer = embeds.dataPointer.assumingMemoryBound(to: Float16.self)
        let biasPointer = bias.dataPointer.assumingMemoryBound(to: Float16.self)
        let positionPointer = positions.dataPointer.assumingMemoryBound(to: Float16.self)
        let poolPointer = pool.dataPointer.assumingMemoryBound(to: Float16.self)
        biasPointer.update(repeating: -10_000, count: length * length)
        positionPointer.update(repeating: 0, count: length)
        poolPointer.update(repeating: 0, count: Self.packSlots * length)
        var offset = 0
        for (slot, ids) in sequences.enumerated() {
            writeEmbeddings(ids, to: embedPointer + offset * Self.hiddenSize)
            let weight = Float16(1 / Float(ids.count))
            for row in offset..<(offset + ids.count) {
                for column in offset..<(offset + ids.count) { biasPointer[row * length + column] = 0 }
                positionPointer[row] = Float16(row - offset)
                poolPointer[slot * length + row] = weight
            }
            offset += ids.count
        }
        // Padding rows attend to themselves so their softmax stays finite; the pool ignores them.
        writeEmbeddings(
            [Int32](repeating: tokenizer.padId, count: length - offset), to: embedPointer + offset * Self.hiddenSize
        )
        for row in offset..<length { biasPointer[row * length + row] = 0 }
        let input = try MLDictionaryFeatureProvider(dictionary: [
            "inputs_embeds": MLFeatureValue(multiArray: embeds), "attention_bias": MLFeatureValue(multiArray: bias),
            "positions": MLFeatureValue(multiArray: positions), "pool": MLFeatureValue(multiArray: pool)
        ])
        let output = try await packModel.prediction(from: input)
        guard let matrix = output.featureValue(for: "embedding")?.multiArrayValue,
              matrix.count == Self.packSlots * Self.dimension else {
            throw Self.predictionFailed("the packed embedding output is missing")
        }
        // [8, 768] or [1, 8, 768]: the row stride is the second-to-last one.
        let rowStride = matrix.strides[matrix.strides.count - 2].intValue
        return (0..<sequences.count).map { Self.floats(of: matrix, from: $0 * rowStride) }
    }

    /// One `embed_<length>` call on the smallest function that fits `ids`; padding is masked out.
    private func embedSingle(_ ids: [Int32]) async throws -> [Float] {
        try await run(count: ids.count) { destination, length in
            writeEmbeddings(ids + [Int32](repeating: tokenizer.padId, count: length - ids.count), to: destination)
        }
    }

    // MARK: - Media tokens

    static let audioStartId: Int32 = 256_000 // <|audio>
    static let audioEndId: Int32 = 258_883 // <audio|>
    static let imageStartId: Int32 = 255_999 // <|image>
    static let imageEndId: Int32 = 258_882 // <image|>

    /// One audio window, `<bos> <|audio> tokens <audio|> <eos>`, where `tokens` are the first `count` rows of an
    /// `EmbeddingGemma2Audio` output. The vector is L2-normalized and shares the text vector space.
    func embed(audioTokens tokens: MLMultiArray, count: Int) async throws -> [Float] {
        try await embed(media: tokens, count: count, start: Self.audioStartId, end: Self.audioEndId)
    }

    /// One image, `<bos> <|image> tokens <image|> <eos>`, with `tokens` from `EmbeddingGemma2Vision`. The
    /// vector is L2-normalized and shares the text vector space.
    func embed(imageTokens tokens: MLMultiArray, count: Int) async throws -> [Float] {
        try await embed(media: tokens, count: count, start: Self.imageStartId, end: Self.imageEndId)
    }

    private func embed(media tokens: MLMultiArray, count: Int, start: Int32, end: Int32) async throws -> [Float] {
        let total = count + 4
        guard count > 0, tokens.shape.count >= 2, count <= tokens.shape[tokens.shape.count - 2].intValue,
              (tokens.shape.last?.intValue ?? 0) >= Self.hiddenSize else {
            throw Self.predictionFailed("the media encoder returned \(tokens.shape) for \(count) tokens")
        }
        let tokenStride = tokens.strides[tokens.strides.count - 2].intValue
        let vector = try await run(count: total) { destination, length in
            writeEmbeddings([tokenizer.bosId, start], to: destination)
            let target = destination + 2 * Self.hiddenSize
            let isHalf = tokens.dataType == .float16
            for row in 0..<count {
                for column in 0..<Self.hiddenSize {
                    let index = row * tokenStride + column
                    target[row * Self.hiddenSize + column] = isHalf
                        ? tokens.dataPointer.assumingMemoryBound(to: Float16.self)[index]
                        : Float16(tokens.dataPointer.assumingMemoryBound(to: Float.self)[index])
                }
            }
            writeEmbeddings(
                [end, tokenizer.eosId] + [Int32](repeating: tokenizer.padId, count: length - total),
                to: destination + (2 + count) * Self.hiddenSize
            )
        }
        return WindowedTextEmbedder.l2Normalized(vector)
    }

    /// One `embed_<length>` call on the smallest function that holds `count` rows: `fill` writes all `length`
    /// fp16 input rows, and only the first `count` are attended.
    private func run(
        count: Int, fill: (UnsafeMutablePointer<Float16>, Int) throws -> Void
    ) async throws -> [Float] {
        guard let length = Self.lengths.first(where: { $0 >= count }), let model = models[length] else {
            throw Self.predictionFailed("no function fits \(count) tokens")
        }
        let embeds = try Self.array([1, length, Self.hiddenSize])
        let mask = try Self.array([1, length])
        let maskPointer = mask.dataPointer.assumingMemoryBound(to: Float16.self)
        try fill(embeds.dataPointer.assumingMemoryBound(to: Float16.self), length)
        for position in 0..<length { maskPointer[position] = position < count ? 1 : 0 }
        let input = try MLDictionaryFeatureProvider(dictionary: [
            "inputs_embeds": MLFeatureValue(multiArray: embeds), "attention_mask": MLFeatureValue(multiArray: mask)
        ])
        let output = try await model.prediction(from: input)
        guard let vector = output.featureValue(for: "embedding")?.multiArrayValue,
              vector.count == Self.dimension else {
            throw Self.predictionFailed("the embedding output is missing or has the wrong size")
        }
        return Self.floats(of: vector, from: 0)
    }

    /// Token rows (bf16 → × √512 → fp16) for `ids`, written contiguously at `destination` via the 128 KB exact LUT.
    private func writeEmbeddings(_ ids: [Int32], to destination: UnsafeMutablePointer<Float16>) {
        guard !ids.isEmpty else { return }
        let rows = table.count / (Self.hiddenSize * 2)
        table.withUnsafeBytes { raw in
            let bf16 = raw.bindMemory(to: UInt16.self)
            Self.scaledBF16Table.withUnsafeBufferPointer { lut in
                guard let lutBase = lut.baseAddress, let tableBase = bf16.baseAddress else { return }
                var previousID: Int32?
                for (position, id) in ids.enumerated() {
                    let target = destination + position * Self.hiddenSize
                    if previousID == id, position > 0 {
                        target.update(from: destination + (position - 1) * Self.hiddenSize, count: Self.hiddenSize)
                        continue
                    }
                    previousID = id
                    let source = tableBase + min(max(Int(id), 0), rows - 1) * Self.hiddenSize
                    for column in 0..<Self.hiddenSize {
                        target[column] = lutBase[Int(source[column])]
                    }
                }
            }
        }
    }

}

extension EmbeddingGemma2TextModel {
    private struct PackBin {
        var used: Int
        var indices: [Int]
    }

    /// Groups token sequences into model calls using best-fit decreasing packing: multiple `<= 256`-token texts
    /// share one `pack_256` call (up to eight per call), while lone or `> 256`-token texts use `embed_<length>`.
    static func plan(tokenCounts: [Int]) -> [Job] {
        var packCandidates: [(index: Int, count: Int)] = []
        var singles: [Int] = []
        for (index, count) in tokenCounts.enumerated() {
            if count <= packLength {
                packCandidates.append((index, max(0, count)))
            } else {
                singles.append(index)
            }
        }
        packCandidates.sort { lhs, rhs in
            lhs.count != rhs.count ? lhs.count > rhs.count : lhs.index < rhs.index
        }
        let bins = bestFitBins(for: packCandidates)
        var packedJobs: [Job] = []
        for bin in bins {
            if bin.indices.count >= 2 {
                packedJobs.append(Job(indices: bin.indices, packed: true))
            } else if let lone = bin.indices.first {
                singles.append(lone)
            }
        }
        singles.sort()
        return packedJobs + singles.map { Job(indices: [$0], packed: false) }
    }

    private static func bestFitBins(for candidates: [(index: Int, count: Int)]) -> [PackBin] {
        var bins: [PackBin] = []
        for candidate in candidates {
            var bestBin: Int?
            var tightestRemaining = Int.max
            for (binIndex, bin) in bins.enumerated() where bin.indices.count < packSlots {
                let remaining = packLength - (bin.used + candidate.count)
                if remaining >= 0, remaining < tightestRemaining {
                    tightestRemaining = remaining
                    bestBin = binIndex
                }
            }
            if let bestBin {
                bins[bestBin].used += candidate.count
                bins[bestBin].indices.append(candidate.index)
            } else {
                bins.append(PackBin(used: candidate.count, indices: [candidate.index]))
            }
        }
        return bins
    }

    fileprivate static func array(_ shape: [Int]) throws -> MLMultiArray {
        try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float16)
    }

    /// `dimension` values starting at `start`, whether the model answered in fp16 or fp32.
    fileprivate static func floats(of array: MLMultiArray, from start: Int) -> [Float] {
        if array.dataType == .float16 {
            let pointer = array.dataPointer.assumingMemoryBound(to: Float16.self)
            return (0..<dimension).map { Float(pointer[start + $0]) }
        }
        let pointer = array.dataPointer.assumingMemoryBound(to: Float.self)
        return Array(UnsafeBufferPointer(start: pointer + start, count: dimension))
    }

    fileprivate static func invalidAsset(_ reason: String) -> SmithError {
        SmithError(
            code: "model_asset_invalid",
            message: "Invalid EmbeddingGemma 2 asset: \(reason).",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Run cobble ml warm --models embeddings to restore the model files."
        )
    }

    fileprivate static func predictionFailed(_ reason: String) -> SmithError {
        SmithError(
            code: "embedding_failed",
            message: "EmbeddingGemma 2 Text could not embed this batch: \(reason).",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}

private extension Array where Element: Sendable {
    func asyncMap<Output>(_ transform: (Element) async throws -> Output) async rethrows -> [Output] {
        var results: [Output] = []
        results.reserveCapacity(count)
        for element in self { results.append(try await transform(element)) }
        return results
    }
}
