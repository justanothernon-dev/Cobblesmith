import AVFoundation
import Foundation
import GrannyCore
import GrannyTranscription

/// Generates invented synthetic audio files and runs CLI subprocesses for acceptance tests.
enum AudioFixtureBuilder {
    struct ProcessRunResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    static func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Writes a synthetic 44.1 kHz stereo sine-wave WAV file.
    static func writeSineWAV(
        to url: URL,
        durationSeconds: Double = 0.6,
        sampleRate: Double = 44_100,
        channels: AVAudioChannelCount = 2
    ) throws {
        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: sampleRate,
            channels: channels
        ) else {
            throw NSError(domain: "AudioFixtureBuilder", code: 1)
        }
        let frameCount = AVAudioFrameCount(durationSeconds * sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw NSError(domain: "AudioFixtureBuilder", code: 2)
        }
        buffer.frameLength = frameCount
        if let channelData = buffer.floatChannelData {
            for channel in 0..<Int(channels) {
                let ptr = channelData[channel]
                for frame in 0..<Int(frameCount) {
                    let time = Double(frame) / sampleRate
                    ptr[frame] = Float(sin(2.0 * Double.pi * 440.0 * time) * 0.25)
                }
            }
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: Int(channels),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        try file.write(from: buffer)
    }

    private final class TranscodeBox: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        let writer: AVAssetWriter
        let input: AVAssetWriterInput

        init(
            reader: AVAssetReader,
            output: AVAssetReaderTrackOutput,
            writer: AVAssetWriter,
            input: AVAssetWriterInput
        ) {
            self.reader = reader
            self.output = output
            self.writer = writer
            self.input = input
        }
    }

    /// Transcodes a synthetic WAV source into an AAC `.m4a` container off Swift's cooperative pool.
    static func writeSyntheticM4A(to url: URL, durationSeconds: Double = 0.6) async throws {
        let scratchDir = try makeTempDirectory(prefix: "granny-m4a-src")
        defer { try? FileManager.default.removeItem(at: scratchDir) }
        let wavURL = scratchDir.appendingPathComponent("source.wav")
        try writeSineWAV(to: wavURL, durationSeconds: durationSeconds)

        let asset = AVURLAsset(url: wavURL)
        guard let audioTrack = try await asset.loadTracks(withMediaType: .audio).first else {
            throw NSError(domain: "AudioFixtureBuilder", code: 3)
        }
        let box = try makeM4ATranscodeBox(asset: asset, track: audioTrack, outputURL: url)
        try await runM4ATranscode(box)
    }

    private static func makeM4ATranscodeBox(
        asset: AVURLAsset,
        track: AVAssetTrack,
        outputURL: URL
    ) throws -> TranscodeBox {
        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
        )
        reader.add(readerOutput)

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .m4a)
        let writerInput = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 64_000
            ]
        )
        writerInput.expectsMediaDataInRealTime = false
        writer.add(writerInput)
        return TranscodeBox(reader: reader, output: readerOutput, writer: writer, input: writerInput)
    }

    private static func runM4ATranscode(_ box: TranscodeBox) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let queue = DispatchQueue(label: "dev.grannyswift.fixture-m4a-transcode")
            box.reader.startReading()
            box.writer.startWriting()
            box.writer.startSession(atSourceTime: .zero)
            box.input.requestMediaDataWhenReady(on: queue) {
                while box.input.isReadyForMoreMediaData {
                    if let buffer = box.output.copyNextSampleBuffer() {
                        box.input.append(buffer)
                    } else {
                        box.input.markAsFinished()
                        box.writer.finishWriting {
                            if box.writer.status == .completed {
                                continuation.resume()
                            } else {
                                continuation.resume(
                                    throwing: box.writer.error ?? NSError(domain: "AudioFixtureBuilder", code: 4)
                                )
                            }
                        }
                        break
                    }
                }
            }
        }
    }

    static func locateGrannyExecutable(repoRoot: URL) throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/out/Products/Debug/granny"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/granny"),
            repoRoot.appendingPathComponent(".build/debug/granny")
        ]
        if let newest = newestExecutable(among: candidates) {
            return newest
        }
        let buildProc = Process()
        buildProc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        buildProc.arguments = ["swift", "build", "--product", "granny"]
        buildProc.currentDirectoryURL = repoRoot
        try buildProc.run()
        buildProc.waitUntilExit()
        if let newest = newestExecutable(among: candidates) {
            return newest
        }
        throw GrannyError(
            code: "binary_not_found",
            message: "Built granny binary not found under .build.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    private static func newestExecutable(among urls: [URL]) -> URL? {
        let existing = urls.filter { FileManager.default.isExecutableFile(atPath: $0.path) }
        return existing.max { lhs, rhs in
            let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            return lhsDate < rhsDate
        }
    }

    static func runProcess(
        executable: URL,
        arguments: [String],
        environment: [String: String]? = nil
    ) throws -> ProcessRunResult {
        let captureDir = try makeTempDirectory(prefix: "granny-proc-io")
        defer { try? FileManager.default.removeItem(at: captureDir) }
        let outURL = captureDir.appendingPathComponent("stdout")
        let errURL = captureDir.appendingPathComponent("stderr")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: outURL)
        let errHandle = try FileHandle(forWritingTo: errURL)

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if var environment {
            environment.removeValue(forKey: "GRANNY_IN_PERMISSION_HOST")
            process.environment = environment
        }
        process.standardOutput = outHandle
        process.standardError = errHandle
        do {
            try process.run()
        } catch {
            try? outHandle.close()
            try? errHandle.close()
            throw error
        }
        process.waitUntilExit()
        try? outHandle.close()
        try? errHandle.close()

        let outData = (try? Data(contentsOf: outURL)) ?? Data()
        let errData = (try? Data(contentsOf: errURL)) ?? Data()
        return ProcessRunResult(
            exitCode: process.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }

    static func runProcessAsync(
        executable: URL,
        arguments: [String],
        environment: [String: String]? = nil
    ) async throws -> ProcessRunResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try runProcess(
                        executable: executable, arguments: arguments, environment: environment
                    ))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

/// Deterministic fixture `TranscriptionEngine` recording invocations for acceptance tests.
final class RecordingFixtureEngine: TranscriptionEngine, @unchecked Sendable {
    private let lock = NSLock()
    private let output: RawTranscriptionOutput
    private let offlineError: GrannyError?
    private var configs: [EngineConfiguration] = []
    private var prepareCountValue = 0

    init(output: RawTranscriptionOutput, offlineError: GrannyError? = nil) {
        self.output = output
        self.offlineError = offlineError
    }

    var recordedConfigurations: [EngineConfiguration] {
        lock.withLock { configs }
    }

    var prepareCount: Int {
        lock.withLock { prepareCountValue }
    }

    private func record(_ configuration: EngineConfiguration, isPrepare: Bool) {
        lock.withLock {
            if isPrepare {
                prepareCountValue += 1
            }
            configs.append(configuration)
        }
    }

    func prepare(configuration: EngineConfiguration) async throws {
        record(configuration, isPrepare: true)
        if configuration.offline, let offlineError {
            throw offlineError
        }
    }

    func transcribe(
        stagedPCMURL: URL,
        duration: Double,
        configuration: EngineConfiguration
    ) async throws -> RawTranscriptionOutput {
        _ = (stagedPCMURL, duration)
        record(configuration, isPrepare: false)
        if configuration.offline, let offlineError {
            throw offlineError
        }
        return output
    }
}
