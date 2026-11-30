import AVFoundation
import Foundation
import GrannyCore
import GrannyTestSupport
import GrannyTranscription

/// Generates invented synthetic audio files and runs CLI subprocesses for acceptance tests.
enum AudioFixtureBuilder {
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

    /// Transcodes a synthetic WAV source into an AAC `.m4a` container via macOS `afconvert`.
    static func writeSyntheticM4A(to url: URL, durationSeconds: Double = 0.6) async throws {
        let scratchDir = try makeTempDirectory(prefix: "granny-m4a-src")
        defer { try? FileManager.default.removeItem(at: scratchDir) }
        let wavURL = scratchDir.appendingPathComponent("source.wav")
        try writeSineWAV(to: wavURL, durationSeconds: durationSeconds)

        let result = try await runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/afconvert"),
            arguments: ["-f", "m4af", "-d", "aac", wavURL.path, url.path]
        )
        guard result.exitCode == 0, FileManager.default.fileExists(atPath: url.path) else {
            throw GrannyError(
                code: "fixture_m4a_failed",
                message: "afconvert failed (\(result.exitCode)): \(result.stderr)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }

    static func locateGrannyExecutable(repoRoot: URL) async throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/out/Products/Debug/granny"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/granny"),
            repoRoot.appendingPathComponent(".build/debug/granny")
        ]
        if let newest = newestExecutable(among: candidates) {
            return newest
        }
        _ = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--product", "granny"], workingDirectory: repoRoot
        )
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
        executable: URL, arguments: [String], environment: [String: String]? = nil
    ) async throws -> TestProcessOutput {
        var environment = environment
        environment?.removeValue(forKey: "GRANNY_IN_PERMISSION_HOST")
        return try await TestProcess.run(executable: executable, arguments: arguments, environment: environment)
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
