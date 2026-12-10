// Adapted from FluidInference/FluidUse v0.4.0 (Apache-2.0), Sources/FluidUse/EmbeddingGemma2.
@preconcurrency import AVFoundation
@preconcurrency import CoreML
import CoreGraphics
import Foundation
import ImageIO
import SmithCore
import SmithMLContract

/// GPU-placed `EmbeddingGemma 2` audio encoder: 10 s windows of 16 kHz mono audio go through
/// `EmbeddingGemma2Audio.mlmodelc` (log-mel + conformer, on the GPU so it never contends with the Neural Engine)
/// and then through `EmbeddingGemma2TextModel`, so recordings land in the text vector space.
public final class EmbeddingGemma2Audio: Sendable {
    public static let defaultComputeUnits: MLComputeUnits = .cpuAndGPU
    public static let sampleRate = 16_000
    public static let windowSamples = 160_000
    static let leftPad = 160
    static let frames = 1_000
    static let hop = 160
    static let frameLength = 320
    static let compiledName = "EmbeddingGemma2Audio.mlmodelc"

    /// One embedded window of a recording.
    public struct Window: Sendable, Equatable {
        public let start: TimeInterval
        public let duration: TimeInterval
        public let embedding: [Float]

        public init(start: TimeInterval, duration: TimeInterval, embedding: [Float]) {
            self.start = start
            self.duration = duration
            self.embedding = embedding
        }
    }

    let text: EmbeddingGemma2TextModel
    private let model: MLModel

    private init(text: EmbeddingGemma2TextModel, model: MLModel) {
        self.text = text
        self.model = model
    }

    /// Loads `EmbeddingGemma2Audio.mlmodelc` from `directory` beside an already loaded text model.
    static func load(
        text: EmbeddingGemma2TextModel, directory: URL, computeUnits: MLComputeUnits = defaultComputeUnits
    ) async throws -> EmbeddingGemma2Audio {
        let model = try await EmbeddingGemma2Media.loadModel(
            directory.appendingPathComponent(compiledName, isDirectory: true), functionName: nil,
            computeUnits: computeUnits
        )
        return EmbeddingGemma2Audio(text: text, model: model)
    }

    /// Mel frames with real audio in a window of `samples` samples. Frame i reads padded samples from `160 i`
    /// (after the feature extractor's 160-sample left pad) and counts once its 320 analysis samples are real,
    /// so a full 10 s window counts all 1,000 frames and a clip under 10 ms counts none.
    public static func validFrames(samples: Int) -> Int {
        let real = leftPad + min(max(samples, 0), windowSamples)
        return real < frameLength ? 0 : min(frames, (real - frameLength) / hop + 1)
    }

    /// Audio tokens for `validFrames` frames: two stride-2 convolutions, so token k is valid when frame 4k is.
    public static func tokenCount(validFrames: Int) -> Int {
        (max(validFrames, 0) + 3) / 4
    }

    /// One item vector for a whole recording: the mean of its window vectors, rescaled to unit length.
    public static func poolWindows(_ windows: [Window]) throws -> [Float] {
        try WindowedTextEmbedder.pooled(windows.map(\.embedding))
    }

    /// Embedding of up to 10 s of 16 kHz mono audio.
    func embed(window: ArraySlice<Float>) async throws -> [Float] {
        let count = min(window.count, Self.windowSamples)
        let validFrames = Self.validFrames(samples: count)
        let tokenCount = Self.tokenCount(validFrames: validFrames)
        guard tokenCount > 0 else { throw EmbeddingGemma2Media.failed("an audio window is too short to embed") }
        let waveform = try MLMultiArray(
            shape: [1, NSNumber(value: Self.windowSamples + Self.leftPad)], dataType: .float32
        )
        let mask = try MLMultiArray(shape: [1, NSNumber(value: Self.frames)], dataType: .float16)
        let wave = waveform.dataPointer.assumingMemoryBound(to: Float.self)
        wave.update(repeating: 0, count: Self.windowSamples + Self.leftPad)
        window.prefix(count).withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress { (wave + Self.leftPad).update(from: base, count: buffer.count) }
        }
        let maskPointer = mask.dataPointer.assumingMemoryBound(to: Float16.self)
        for frame in 0..<Self.frames { maskPointer[frame] = frame < validFrames ? 1 : 0 }
        let input = try MLDictionaryFeatureProvider(dictionary: [
            "waveform": MLFeatureValue(multiArray: waveform), "frame_mask": MLFeatureValue(multiArray: mask)
        ])
        let output = try await model.prediction(from: input)
        guard let tokens = output.featureValue(for: "audio_tokens")?.multiArrayValue else {
            throw EmbeddingGemma2Media.failed("the audio encoder returned no audio_tokens")
        }
        return try await text.embed(audioTokens: tokens, count: tokenCount)
    }

    /// Convert one track to 16 kHz mono PCM as the model consumes it. A sub-half-second final
    /// window is useful for a short recording but is discarded after any complete window.
    static func mapWindows<Value: Sendable>(
        contentsOf url: URL, transform: ([Float]) async throws -> Value
    ) async throws -> [Value] {
        try Task.checkCancellation()
        let failure = SmithError(code: "unsupported_media", message: "Could not decode audio from \(url.path).",
                                 exitCode: .usageError)
        let stream = try await openPCMTrack(url, failure: failure)
        defer { stream.close() }
        var window: [Float] = []
        window.reserveCapacity(windowSamples)
        var results: [Value] = []
        while let samples = try await readPacket(from: stream, failure: failure) {
            var start = 0
            while start < samples.count {
                let end = start + min(windowSamples - window.count, samples.count - start)
                window.append(contentsOf: samples[start..<end].lazy.map { Float($0) / 32_768 })
                start = end
                if window.count == windowSamples {
                    results.append(try await transform(window))
                    try Task.checkCancellation()
                    window.removeAll(keepingCapacity: true)
                }
            }
        }
        try Task.checkCancellation()
        guard !results.isEmpty || !window.isEmpty else { throw failure }
        if !window.isEmpty && (results.isEmpty || window.count >= sampleRate / 2) {
            results.append(try await transform(window))
            try Task.checkCancellation()
        }
        return results
    }

    /// Serialized off-cooperative-pool queue avoids AVAssetReader/MediaToolbox races and 3-core pool starvation.
    private static let decodeQueue = DispatchQueue(
        label: "dev.cobblesmith.embeddinggemma2-audio-decode", qos: .userInitiated
    )

    private final class PCMStreamBox: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        private let lock = NSLock()
        private var closed = false

        init(reader: AVAssetReader, output: AVAssetReaderTrackOutput) {
            self.reader = reader
            self.output = output
        }

        var isClosed: Bool { lock.withLock { closed } }

        func close() {
            let shouldCancel = lock.withLock {
                let first = !closed
                closed = true
                return first
            }
            guard shouldCancel else { return }
            EmbeddingGemma2Audio.decodeQueue.async { [reader] in
                if reader.status == .reading { reader.cancelReading() }
            }
        }
    }

    private static func readPacket(from stream: PCMStreamBox, failure: SmithError) async throws -> [Int16]? {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                decodeQueue.async {
                    do {
                        guard !stream.isClosed else { throw CancellationError() }
                        guard let sample = stream.output.copyNextSampleBuffer() else {
                            if stream.reader.status == .failed { throw failure }
                            continuation.resume(returning: nil)
                            return
                        }
                        continuation.resume(returning: try decodeInt16Samples(sample, failure: failure))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            stream.close()
        }
    }

    private static func decodeInt16Samples(_ sample: CMSampleBuffer, failure: SmithError) throws -> [Int16] {
        let count = CMSampleBufferGetNumSamples(sample)
        guard count > 0, let block = CMSampleBufferGetDataBuffer(sample) else { return [] }
        let byteCount = CMBlockBufferGetDataLength(block)
        guard byteCount == count * MemoryLayout<Int16>.size else { throw failure }
        var samples = [Int16](repeating: 0, count: count)
        let status = samples.withUnsafeMutableBytes { destination -> OSStatus in
            guard let base = destination.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteCount, destination: base)
        }
        guard status == kCMBlockBufferNoErr else { throw failure }
        return samples
    }

    private static func openPCMTrack(_ url: URL, failure: SmithError) async throws -> PCMStreamBox {
        let asset = AVURLAsset(url: url)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SmithError(code: "file_not_found", message: "Media file not found at \(url.path).",
                             exitCode: .notFound)
        }
        let track: AVAssetTrack
        do {
            guard let loaded = try await asset.loadTracks(withMediaType: .audio).first else { throw failure }
            track = loaded
        } catch {
            try Task.checkCancellation()
            throw failure
        }
        return try await withCheckedThrowingContinuation { continuation in
            decodeQueue.async {
                do {
                    let reader = try AVAssetReader(asset: asset)
                    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
                        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
                    ])
                    output.alwaysCopiesSampleData = false
                    guard reader.canAdd(output) else { throw failure }
                    reader.add(output)
                    guard reader.startReading() else { throw failure }
                    continuation.resume(returning: PCMStreamBox(reader: reader, output: output))
                } catch {
                    continuation.resume(throwing: failure)
                }
            }
        }
    }
}

/// GPU-placed `EmbeddingGemma 2` vision encoder: an image is resized and cut into 16 px patches the way the
/// Hugging Face `Gemma4ImageProcessor` does, encoded by `EmbeddingGemma2Vision.mlmodelc` (ViT + 3x3 pooling, on
/// the GPU), and the pooled tokens are embedded by `EmbeddingGemma2TextModel`, so images share the text space.
public final class EmbeddingGemma2Vision: Sendable {
    public static let defaultComputeUnits: MLComputeUnits = .cpuAndGPU
    /// Images of one batch that may run at once.
    public static let maxInFlight = 4
    static let patchSize = 16
    static let pooling = 3
    static let patchValues = 768
    static let tableRows = 1_024
    /// Larger sources are decoded at this longest edge first; every budget resizes far below it.
    static let decodeLimit = 2_048
    static let compiledName = "EmbeddingGemma2Vision.mlmodelc"
    static let positionTableName = "position_embeddings.f16"

    /// Soft tokens per image. More tokens keep more detail and cost more time.
    public enum Budget: Int, CaseIterable, Codable, Sendable {
        case fast = 70
        case balanced = 140
        case detailed = 280

        public var patches: Int { rawValue * 9 }

        public init(_ budget: EmbedMediaVisionBudget) {
            switch budget {
            case .fast: self = .fast
            case .balanced: self = .balanced
            case .detailed: self = .detailed
            }
        }
    }

    public struct PixelSize: Sendable, Equatable {
        public let width: Int
        public let height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    let text: EmbeddingGemma2TextModel
    let budget: Budget
    private let model: MLModel
    private let positionTable: Data

    private init(text: EmbeddingGemma2TextModel, budget: Budget, model: MLModel, positionTable: Data) {
        self.text = text
        self.budget = budget
        self.model = model
        self.positionTable = positionTable
    }

    /// Loads the `vision_<budget>` function of `EmbeddingGemma2Vision.mlmodelc` and its position table.
    static func load(
        text: EmbeddingGemma2TextModel, directory: URL, budget: Budget,
        computeUnits: MLComputeUnits = defaultComputeUnits
    ) async throws -> EmbeddingGemma2Vision {
        let tableURL = directory.appendingPathComponent(positionTableName)
        guard let table = try? Data(contentsOf: tableURL, options: .alwaysMapped),
              table.count == 2 * tableRows * patchValues * 2 else {
            throw EmbeddingGemma2Media.invalidAsset("\(positionTableName) is missing or malformed in \(directory.path)")
        }
        let model = try await EmbeddingGemma2Media.loadModel(
            directory.appendingPathComponent(compiledName, isDirectory: true),
            functionName: "vision_\(budget.rawValue)", computeUnits: computeUnits
        )
        return EmbeddingGemma2Vision(text: text, budget: budget, model: model, positionTable: table)
    }

    /// The largest aspect-preserving size whose sides are multiples of 48 px and which holds at most
    /// `budget.patches` 16 px patches (HF `get_aspect_ratio_preserving_size`).
    public static func targetSize(width: Int, height: Int, budget: Budget) -> PixelSize {
        let side = patchSize * pooling
        let width = max(width, 1)
        let height = max(height, 1)
        let factor = (Double(budget.patches * patchSize * patchSize) / Double(width * height)).squareRoot()
        var targetWidth = Int((factor * Double(width) / Double(side)).rounded(.down)) * side
        var targetHeight = Int((factor * Double(height) / Double(side)).rounded(.down)) * side
        let maxSide = (budget.patches / (pooling * pooling)) * side
        if targetHeight == 0 {
            targetHeight = side
            targetWidth = min(max(width / height, 1) * side, maxSide)
        } else if targetWidth == 0 {
            targetWidth = side
            targetHeight = min(max(height / width, 1) * side, maxSide)
        }
        return PixelSize(width: targetWidth, height: targetHeight)
    }

    /// Decodes an image file ImageIO reads, upright and no larger than `decodeLimit` on its longest edge.
    static func image(contentsOf url: URL) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: decodeLimit
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw SmithError(
                code: "unsupported_media",
                message: "Could not decode an image from \(url.path).",
                exitCode: .usageError,
                hint: "Use an image file macOS ImageIO reads, such as JPEG, HEIC, or PNG."
            )
        }
        return image
    }

    /// L2-normalized embedding of one image in the text vector space.
    func embed(image: CGImage) async throws -> (vector: [Float], tokens: Int) {
        let size = Self.targetSize(width: image.width, height: image.height, budget: budget)
        let pixels = try Self.rgba(image, width: size.width, height: size.height)
        let columns = size.width / Self.patchSize
        let rows = size.height / Self.patchSize
        let count = columns * rows
        let total = budget.patches
        guard count <= total, columns <= Self.tableRows, rows <= Self.tableRows else {
            throw EmbeddingGemma2Media.failed("an image needs \(count) patches; the budget has \(total)")
        }
        let inputs = try VisionInputs(total: total, tokens: budget.rawValue, columns: columns, width: size.width)
        positionTable.withUnsafeBytes { raw in
            let table = raw.bindMemory(to: Float16.self)
            for row in 0..<rows {
                for column in 0..<columns { inputs.write(row: row, column: column, pixels: pixels, table: table) }
            }
        }
        let output = try await model.prediction(from: inputs.provider())
        guard let imageTokens = output.featureValue(for: "image_tokens")?.multiArrayValue else {
            throw EmbeddingGemma2Media.failed("the vision encoder returned no image_tokens")
        }
        let tokens = count / (Self.pooling * Self.pooling)
        return (try await text.embed(imageTokens: imageTokens, count: tokens), tokens)
    }

    /// RGBA8 pixels of `image` drawn at `width` x `height` with high-quality interpolation.
    static func rgba(_ image: CGImage, width: Int, height: Int) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                      data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw EmbeddingGemma2Media.failed("an image could not be drawn for the encoder") }
        return pixels
    }
}
