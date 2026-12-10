import AVFoundation
import Foundation
import SmithCore

/// Metadata for a temporary 16 kHz mono PCM file decoded from an Apple media container.
public struct StagedAudio: Sendable, Equatable {
    public let url: URL
    public let duration: Double
    public let sampleRate: Int
    public let channels: Int
    public let startOffset: Double

    public init(
        url: URL,
        duration: Double,
        sampleRate: Int = 16_000,
        channels: Int = 1,
        startOffset: Double = 0
    ) {
        self.url = url
        self.duration = duration
        self.sampleRate = sampleRate
        self.channels = channels
        self.startOffset = startOffset
    }
}

/// Decodes AVFoundation-supported audio and video containers into temporary 16 kHz mono PCM via `AVAssetReader`.
public enum MediaAudioDecoder {
    /// Common audio and video extensions decoded natively by macOS `AVAssetReader` (not enforced as a rigid gate).
    public static let supportedExtensions: Set<String> = [
        "wav", "m4a", "amr", "qta", "caf", "mp3", "flac", "aac", "aif", "aiff", "mp4", "mov"
    ]

    public static func withStagedPCM<T: Sendable>(
        from inputURL: URL,
        temporaryRoot: URL = FileManager.default.temporaryDirectory,
        operation: (StagedAudio) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let files = FileManager.default
        try checkReadableFile(inputURL)

        let (reader, output) = try await makeReader(for: inputURL)
        try Task.checkCancellation()
        let directory = temporaryRoot.appendingPathComponent("cobble-pcm-\(UUID().uuidString)", isDirectory: true)
        let signalToken = SmithSignalCleanup.register {
            try? FileManager.default.removeItem(at: directory)
        }
        defer {
            try? files.removeItem(at: directory)
            SmithSignalCleanup.unregister(signalToken)
        }
        do {
            try files.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
            if SmithSignalCleanup.isTerminating {
                try? files.removeItem(at: directory)
                throw CancellationError()
            }
        } catch let error as CancellationError {
            throw error
        } catch {
            throw stagingError(error)
        }

        let wav = directory.appendingPathComponent("audio.wav")
        let timing = try await writePCMOffCooperativePool(from: reader, output: output, inputURL: inputURL, to: wav)
        try Task.checkCancellation()
        let staged = StagedAudio(url: wav, duration: timing.duration, startOffset: timing.startOffset)
        let result = try await operation(staged)
        try Task.checkCancellation()
        return result
    }

    /// Where a file's first audio track sits on its own timeline.
    public struct AudioTrackTiming: Sendable, Equatable {
        public let duration: Double
        public let startOffset: Double
    }

    /// Checks, without decoding, that `url` is a readable file with an audio track that holds audio.
    public static func inspect(_ url: URL) async throws -> AudioTrackTiming {
        try Task.checkCancellation()
        try checkReadableFile(url)
        let range: CMTimeRange
        do {
            guard let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).first else {
                throw unsupportedMedia(url)
            }
            range = try await track.load(.timeRange)
        } catch {
            try Task.checkCancellation()
            throw unsupportedMedia(url)
        }
        let duration = range.duration.seconds
        guard duration.isFinite, duration > 0 else { throw unsupportedMedia(url) }
        let start = range.start.seconds
        return AudioTrackTiming(duration: duration, startOffset: start.isFinite && start > 0 ? start : 0)
    }

    private static func checkReadableFile(_ url: URL) throws {
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        guard files.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw SmithError(
                code: "file_not_found",
                message: "Media file not found at \(url.path).",
                exitCode: .notFound
            )
        }
        guard url.isFileURL, !isDirectory.boolValue, files.isReadableFile(atPath: url.path) else {
            throw unsupportedMedia(url)
        }
    }

    private struct DecodedTiming: Sendable {
        let duration: Double
        let startOffset: Double
    }

    /// Serialized decode queue to avoid concurrent `AVAssetReader` / `MediaToolbox` initialization races on macOS 26.
    private static let decodeQueue = DispatchQueue(
        label: "dev.cobblesmith.media-audio-decoder",
        qos: .userInitiated
    )

    private final class ReaderBox: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        private let lock = NSLock()
        private var cancelled = false

        init(reader: AVAssetReader, output: AVAssetReaderTrackOutput) {
            self.reader = reader
            self.output = output
        }

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        func checkCancellation() throws {
            if isCancelled { throw CancellationError() }
        }

        func cancel() {
            lock.withLock {
                cancelled = true
            }
        }
    }

    /// Runs blocking `AVAssetReader` decoding off Swift's cooperative thread pool so parallel tasks cannot deadlock.
    private static func writePCMOffCooperativePool(
        from reader: AVAssetReader,
        output: AVAssetReaderTrackOutput,
        inputURL: URL,
        to wav: URL
    ) async throws -> DecodedTiming {
        let box = ReaderBox(reader: reader, output: output)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                decodeQueue.async {
                    do {
                        let timing = try writePCM(box: box, inputURL: inputURL, to: wav)
                        continuation.resume(returning: timing)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    private static var pcmSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
    }

    private static func makeReader(for url: URL) async throws -> (AVAssetReader, AVAssetReaderTrackOutput) {
        let asset = AVURLAsset(url: url)
        do {
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                throw unsupportedMedia(url)
            }
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: pcmSettings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw unsupportedMedia(url) }
            reader.add(output)
            return (reader, output)
        } catch {
            try Task.checkCancellation()
            throw unsupportedMedia(url)
        }
    }

    private static func writePCM(
        box: ReaderBox,
        inputURL: URL,
        to wav: URL
    ) throws -> DecodedTiming {
        let reader = box.reader
        let output = box.output
        try box.checkCancellation()
        guard reader.startReading() else { throw unsupportedMedia(inputURL) }
        defer {
            if reader.status == .reading { reader.cancelReading() }
        }

        let file = try openPCMFile(at: wav)
        defer { file.close() }

        var frames: AVAudioFramePosition = 0
        var firstPTS: Double?
        while let sample = output.copyNextSampleBuffer() {
            try box.checkCancellation()
            guard sample.numSamples > 0 else { continue }
            if firstPTS == nil {
                firstPTS = validPresentationSeconds(of: sample)
            }
            let buffer = try pcmBuffer(from: sample, format: file.processingFormat, inputURL: inputURL)
            try writeBuffer(buffer, to: file)
            frames += AVAudioFramePosition(buffer.frameLength)
        }

        try box.checkCancellation()
        guard reader.status == .completed, frames > 0 else { throw unsupportedMedia(inputURL) }
        return DecodedTiming(
            duration: Double(frames) / file.processingFormat.sampleRate,
            startOffset: firstPTS ?? 0
        )
    }

    private static func validPresentationSeconds(of sample: CMSampleBuffer) -> Double {
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard pts.isValid, !pts.isIndefinite, pts.seconds.isFinite, pts.seconds > 0 else { return 0 }
        return pts.seconds
    }

    private static func openPCMFile(at wav: URL) throws -> AVAudioFile {
        do {
            return try AVAudioFile(
                forWriting: wav, settings: pcmSettings, commonFormat: .pcmFormatInt16, interleaved: true
            )
        } catch {
            throw stagingError(error)
        }
    }

    private static func writeBuffer(_ buffer: AVAudioPCMBuffer, to file: AVAudioFile) throws {
        do {
            try file.write(from: buffer)
        } catch {
            throw stagingError(error)
        }
    }

    private static func pcmBuffer(
        from sample: CMSampleBuffer,
        format: AVAudioFormat,
        inputURL: URL
    ) throws -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(sample.numSamples)
        guard let description = sample.formatDescription else { throw unsupportedMedia(inputURL) }
        let sampleFormat = AVAudioFormat(cmAudioFormatDescription: description)
        guard sampleFormat.sampleRate == format.sampleRate,
              sampleFormat.channelCount == format.channelCount,
              sampleFormat.commonFormat == format.commonFormat,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw unsupportedMedia(inputURL)
        }
        buffer.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList
        ) == noErr else {
            throw unsupportedMedia(inputURL)
        }
        return buffer
    }

    private static func unsupportedMedia(_ url: URL) -> SmithError {
        SmithError(
            code: "unsupported_media",
            message: "Could not read a supported audio track from \(url.path).",
            exitCode: .usageError,
            hint: "Use a readable audio or video file supported by macOS AVFoundation "
                + "(such as WAV, M4A, AMR, MP3, FLAC, CAF, QTA, MP4, or MOV)."
        )
    }

    private static func stagingError(_ error: any Error) -> SmithError {
        SmithError(
            code: "audio_staging_failed",
            message: "Could not write temporary audio: \(error.localizedDescription)",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
