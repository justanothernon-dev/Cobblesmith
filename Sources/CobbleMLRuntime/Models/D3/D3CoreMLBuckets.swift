// Adapted from FluidInference/FluidUse v0.4.0 (Apache-2.0), Sources/FluidUse/D3/D3Manager.swift and
// Sources/FluidUse/ClefVision/ClefVisionHost.swift.
@preconcurrency import CoreML
import Foundation
import SmithCore
import SmithMLContract

/// Loads one compiled bucket from the model directory on `D3DynamicBucketRuntime.preferredComputeUnits`.
enum D3BucketLoader {
    static func load(_ bucketID: D3BucketID, assets: D3Assets) async throws -> any D3BucketInstance {
        let url = assets.directory.appendingPathComponent(bucketID.compiledModelName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw D3Assets.invalid("\(bucketID.compiledModelName) is missing from \(assets.directory.path)")
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = D3DynamicBucketRuntime.preferredComputeUnits
        let model = try await MLModel.load(contentsOf: url, configuration: configuration)
        if bucketID.isTextBucket {
            return D3TextBucket(bucketID: bucketID, model: model, assets: assets)
        }
        return D3VisionBucket(bucketID: bucketID, model: model, assets: assets, positions: try assets.positionTable())
    }

    static func predictionFailed(_ reason: String) -> SmithError {
        SmithError(
            code: "classification_failed",
            message: "Decision 3.0 mini could not classify this input: \(reason).",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}

/// One text bucket: the fp16 language model over a fixed-length row, with image tokens spliced in at their
/// placeholders, 3-D M-RoPE positions, and the answer head applied on the host in single precision.
final class D3TextBucket: D3BucketInstance {
    let bucketID: D3BucketID
    private let model: MLModel
    private let assets: D3Assets

    init(bucketID: D3BucketID, model: MLModel, assets: D3Assets) {
        self.bucketID = bucketID
        self.model = model
        self.assets = assets
    }

    func evaluate(kind: ClassifySchemaKind, optionKeys: [String]) async throws -> [String: Double] {
        throw D3BucketLoader.predictionFailed("a live bucket needs the rendered prompt's tokens")
    }

    func evaluate(_ input: D3BucketInput) async throws -> [String: Double] {
        guard !input.tokenIDs.isEmpty, input.optionKeys.count <= assets.codes.count else {
            throw D3BucketLoader.predictionFailed("the prompt is empty or has too many options")
        }
        let final = try await finalHidden(ids: input.tokenIDs, images: input.images)
        let hidden = assets.hidden
        var logits = input.optionKeys.indices.map { row in
            var sum = 0.0
            for index in 0..<hidden { sum += Double(assets.readout[row * hidden + index]) * Double(final[index]) }
            return sum / assets.temperature
        }
        let peak = logits.max() ?? 0
        logits = logits.map { exp($0 - peak) }
        let total = logits.reduce(0, +)
        let probabilities = logits.map { $0 / total }
        guard probabilities.allSatisfy(\.isFinite) else { throw D3BucketLoader.predictionFailed("non-finite logits") }
        return Dictionary(zip(input.optionKeys, probabilities)) { first, _ in first }
    }

    private func finalHidden(ids: [Int], images: [D3EncodedImage]) async throws -> [Float] {
        let length = bucketID.maxTokens ?? 0
        guard ids.count <= length else { throw D3BucketLoader.predictionFailed("the prompt overflows its bucket") }
        let hiddenShape = [1, length, assets.hidden].map { NSNumber(value: $0) }
        let hiddenArray = try MLMultiArray(shape: hiddenShape, dataType: .float16)
        let cos = try MLMultiArray(shape: [length, assets.rotaryDim].map { NSNumber(value: $0) }, dataType: .float16)
        let sin = try MLMultiArray(shape: [length, assets.rotaryDim].map { NSNumber(value: $0) }, dataType: .float16)
        let keyValid = try MLMultiArray(shape: [NSNumber(value: length)], dataType: .float16)
        let lastOnehot = try MLMultiArray(shape: [1, NSNumber(value: length)], dataType: .float16)
        try writeEmbeddings(ids: ids, images: images, length: length, into: hiddenArray)
        let valid = keyValid.dataPointer.assumingMemoryBound(to: Float16.self)
        let last = lastOnehot.dataPointer.assumingMemoryBound(to: Float16.self)
        for position in 0..<length {
            valid[position] = position < ids.count ? 1 : 0
            last[position] = position == ids.count - 1 ? 1 : 0
        }
        writeRope(ids: ids, images: images, length: length, cos: cos, sin: sin)
        let features = try MLDictionaryFeatureProvider(dictionary: [
            "hidden": hiddenArray, "cos": cos, "sin": sin, "key_valid": keyValid, "last_onehot": lastOnehot
        ])
        let output = try await model.prediction(from: features)
        guard let array = output.featureValue(for: "final")?.multiArrayValue, array.count == assets.hidden else {
            throw D3BucketLoader.predictionFailed("the model returned no final hidden state")
        }
        return (0..<assets.hidden).map { array[$0].floatValue }
    }

    /// Token embeddings from the memory-mapped table, padded to the bucket, with each image's tokens written
    /// over its run of image placeholders.
    private func writeEmbeddings(ids: [Int], images: [D3EncodedImage], length: Int, into array: MLMultiArray) throws {
        let hidden = assets.hidden
        let destination = array.dataPointer.assumingMemoryBound(to: Float16.self)
        let rows = assets.embeddings.count / (hidden * MemoryLayout<Float16>.size)
        guard ids.allSatisfy({ (0..<rows).contains($0) }) else {
            throw D3BucketLoader.predictionFailed("a token ID is outside the embedding table")
        }
        assets.embeddings.withUnsafeBytes { raw in
            let table = raw.bindMemory(to: Float16.self)
            guard let base = table.baseAddress else { return }
            for position in 0..<length {
                let token = position < ids.count ? ids[position] : assets.padID
                (destination + position * hidden).update(from: base + token * hidden, count: hidden)
            }
        }
        var image = 0
        var position = 0
        while position < ids.count {
            guard ids[position] == assets.imageTokenID, image < images.count else {
                position += 1
                continue
            }
            let encoded = images[image]
            let count = min(encoded.count, ids.count - position)
            for row in 0..<count {
                let target = destination + (position + row) * hidden
                for index in 0..<hidden { target[index] = Float16(encoded.tokens[row * hidden + index]) }
            }
            position += count
            image += 1
        }
    }

    /// Interleaved M-RoPE: frequency `i` reads axis t, h (`i % 3 == 1`) or w (`i % 3 == 2`) within the
    /// sections. Padding repeats the last position, which masked keys and causal tails cannot reach.
    private func writeRope(ids: [Int], images: [D3EncodedImage], length: Int, cos: MLMultiArray, sin: MLMultiArray) {
        let positions = D3TextBucket.mropePositions(
            inputIDs: ids, imageGrids: images.map { ($0.gridHeight, $0.gridWidth) },
            imageTokenID: assets.imageTokenID, mergeSize: assets.vision.mergeSize
        )
        let rotary = assets.rotaryDim
        let half = rotary / 2
        let section = assets.mropeSection
        let axisOf = (0..<half).map { index in
            if index % 3 == 1, index < section[1] * 3 { return 1 }
            if index % 3 == 2, index < section[2] * 3 { return 2 }
            return 0
        }
        let cosine = cos.dataPointer.assumingMemoryBound(to: Float16.self)
        let sine = sin.dataPointer.assumingMemoryBound(to: Float16.self)
        for row in 0..<length {
            for index in 0..<half {
                let position = positions[axisOf[index]][min(row, ids.count - 1)]
                let angle = Double(position) / pow(assets.ropeTheta, Double(2 * index) / Double(rotary))
                let cosValue = Float16(Foundation.cos(angle))
                let sinValue = Float16(Foundation.sin(angle))
                cosine[row * rotary + index] = cosValue
                cosine[row * rotary + index + half] = cosValue
                sine[row * rotary + index] = sinValue
                sine[row * rotary + index + half] = sinValue
            }
        }
    }

    /// 3-D M-RoPE positions `[3][n]`: text tokens advance all three axes together; an image occupies
    /// (t = start, h = start + row, w = start + column) over its merged grid and advances by max(h, w).
    static func mropePositions(
        inputIDs: [Int], imageGrids: [(height: Int, width: Int)], imageTokenID: Int, mergeSize: Int
    ) -> [[Int]] {
        var temporal = [Int](repeating: 0, count: inputIDs.count)
        var vertical = temporal
        var horizontal = temporal
        var cursor = 0
        var index = 0
        var image = 0
        while index < inputIDs.count {
            if inputIDs[index] == imageTokenID, image < imageGrids.count {
                let rows = imageGrids[image].height / mergeSize
                let columns = imageGrids[image].width / mergeSize
                for row in 0..<rows {
                    for column in 0..<columns where index < inputIDs.count {
                        temporal[index] = cursor
                        vertical[index] = cursor + row
                        horizontal[index] = cursor + column
                        index += 1
                    }
                }
                cursor += max(rows, columns)
                image += 1
            } else {
                temporal[index] = cursor
                vertical[index] = cursor
                horizontal[index] = cursor
                cursor += 1
                index += 1
            }
        }
        return [temporal, vertical, horizontal]
    }
}

/// One vision bucket: the fp32 vision tower over a fixed number of patches. It encodes images for the text
/// buckets and answers no question itself.
final class D3VisionBucket: D3BucketInstance {
    let bucketID: D3BucketID
    private let model: MLModel
    private let assets: D3Assets
    private let positions: [Float]

    init(bucketID: D3BucketID, model: MLModel, assets: D3Assets, positions: [Float]) {
        self.bucketID = bucketID
        self.model = model
        self.assets = assets
        self.positions = positions
    }

    func evaluate(kind: ClassifySchemaKind, optionKeys: [String]) async throws -> [String: Double] {
        throw D3BucketLoader.predictionFailed("vision bucket \(bucketID.rawValue) encodes images and answers nothing")
    }

    func encode(_ patches: D3ImagePatches) async throws -> D3EncodedImage {
        let geometry = assets.vision
        let capacity = bucketID.maxPatches ?? 0
        guard patches.count <= capacity else {
            throw D3BucketLoader.predictionFailed("the image overflows vision bucket \(bucketID.rawValue)")
        }
        let inputs = try D3VisionInputs.make(patches, positions: positions, geometry: geometry, capacity: capacity)
        let output = try await model.prediction(from: inputs)
        let merged = patches.count / (geometry.mergeSize * geometry.mergeSize)
        let count = merged * assets.hidden
        guard let array = output.featureValue(for: "tokens")?.multiArrayValue, array.count >= count else {
            throw D3BucketLoader.predictionFailed("the vision tower returned no image tokens")
        }
        let tokens: [Float]
        switch array.dataType {
        case .float32:
            let source = array.dataPointer.assumingMemoryBound(to: Float.self)
            tokens = Array(UnsafeBufferPointer(start: source, count: count))
        case .float16:
            let source = array.dataPointer.assumingMemoryBound(to: Float16.self)
            tokens = (0..<count).map { Float(source[$0]) }
        default:
            tokens = (0..<count).map { array[$0].floatValue }
        }
        return D3EncodedImage(
            tokens: tokens, gridHeight: patches.gridHeight, gridWidth: patches.gridWidth, count: merged
        )
    }
}

/// The vision tower's inputs: padded patches, bilinear-resampled learned positions, axial 2-D rope, and a
/// mask hiding the padding.
enum D3VisionInputs {
    static func make(
        _ patches: D3ImagePatches, positions: [Float], geometry: D3VisionGeometry, capacity: Int
    ) throws -> MLFeatureProvider {
        let shape = { (dims: [Int]) in try MLMultiArray(shape: dims.map { NSNumber(value: $0) }, dataType: .float32) }
        let patchArray = try shape([capacity, geometry.patchDim])
        let positionArray = try shape([capacity, geometry.hidden])
        let cosArray = try shape([capacity, geometry.headDim])
        let sinArray = try shape([capacity, geometry.headDim])
        let maskArray = try shape([1, 1, capacity, capacity])
        for array in [patchArray, positionArray, cosArray, sinArray] {
            array.dataPointer.assumingMemoryBound(to: Float.self).initialize(repeating: 0, count: array.count)
        }
        patches.rows.withUnsafeBufferPointer { rows in
            guard let base = rows.baseAddress else { return }
            patchArray.dataPointer.assumingMemoryBound(to: Float.self).update(from: base, count: rows.count)
        }
        writePositions(patches, table: positions, geometry: geometry, into: positionArray)
        writeRope(patches, geometry: geometry, cos: cosArray, sin: sinArray)
        let mask = maskArray.dataPointer.assumingMemoryBound(to: Float.self)
        for query in 0..<capacity {
            for key in 0..<capacity { mask[query * capacity + key] = key < patches.count ? 0 : -1e4 }
        }
        return try MLDictionaryFeatureProvider(dictionary: [
            "patches": patchArray, "pos_embeds": positionArray, "cos": cosArray, "sin": sinArray, "mask": maskArray
        ])
    }

    /// Bilinear (align-corners) resampling of the `side × side` learned position table onto the patch grid.
    private static func writePositions(
        _ patches: D3ImagePatches, table: [Float], geometry: D3VisionGeometry, into array: MLMultiArray
    ) {
        let hidden = geometry.hidden
        let side = geometry.positionSide
        let destination = array.dataPointer.assumingMemoryBound(to: Float.self)
        let order = D3ImagePreprocessor.mergeOrder(
            gridHeight: patches.gridHeight, gridWidth: patches.gridWidth, mergeSize: geometry.mergeSize
        )
        for (index, cell) in order.enumerated() {
            let rowTaps = axisTaps(index: cell.row, size: patches.gridHeight, side: side)
            let columnTaps = axisTaps(index: cell.column, size: patches.gridWidth, side: side)
            let target = destination + index * hidden
            for (rowTap, rowWeight) in rowTaps {
                for (columnTap, columnWeight) in columnTaps where rowWeight * columnWeight != 0 {
                    let weight = rowWeight * columnWeight
                    let source = (rowTap * side + columnTap) * hidden
                    for dimension in 0..<hidden { target[dimension] += weight * table[source + dimension] }
                }
            }
        }
    }

    /// Axial rope: `[row freqs | column freqs]` over half the head, repeated twice.
    private static func writeRope(
        _ patches: D3ImagePatches, geometry: D3VisionGeometry, cos: MLMultiArray, sin: MLMultiArray
    ) {
        let headDim = geometry.headDim
        let spatial = headDim / 2
        let quarter = spatial / 2
        let frequencies = (0..<quarter).map { 1 / pow(geometry.ropeTheta, Double(2 * $0) / Double(spatial)) }
        let cosine = cos.dataPointer.assumingMemoryBound(to: Float.self)
        let sine = sin.dataPointer.assumingMemoryBound(to: Float.self)
        let order = D3ImagePreprocessor.mergeOrder(
            gridHeight: patches.gridHeight, gridWidth: patches.gridWidth, mergeSize: geometry.mergeSize
        )
        for (index, cell) in order.enumerated() {
            let base = index * headDim
            for offset in 0..<quarter {
                let rowAngle = Double(cell.row) * frequencies[offset]
                let columnAngle = Double(cell.column) * frequencies[offset]
                for copy in [0, spatial] {
                    cosine[base + copy + offset] = Float(Foundation.cos(rowAngle))
                    sine[base + copy + offset] = Float(Foundation.sin(rowAngle))
                    cosine[base + copy + quarter + offset] = Float(Foundation.cos(columnAngle))
                    sine[base + copy + quarter + offset] = Float(Foundation.sin(columnAngle))
                }
            }
        }
    }

    /// Two bilinear taps along one axis, align-corners, clamped at the border.
    static func axisTaps(index: Int, size: Int, side: Int) -> [(Int, Float)] {
        let source = Double(index) * Double(side - 1) / Double(max(size - 1, 1))
        let floor = source.rounded(.down)
        return (0..<2).map { offset in
            let tap = min(max(Int(floor) + offset, 0), side - 1)
            return (tap, Float(max(0, 1 - abs(source - floor - Double(offset)))))
        }
    }
}
