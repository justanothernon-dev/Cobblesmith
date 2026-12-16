import ArgumentParser
import AVFoundation
import Foundation
import SmithCore

public enum SpeechModelID: String, Codable, Sendable, CaseIterable {
    case phonon31m

    public static let standard = SpeechModelID.phonon31m

    /// The voice the model speaks with when the caller names none.
    public var defaultVoice: String {
        switch self {
        case .phonon31m: "en_us_Miles"
        }
    }
}

public enum SpeechAudioContainerFormat: String, Codable, Sendable, CaseIterable, ExpressibleByArgument {
    case wav
    case caf

    public var contentType: String {
        switch self {
        case .wav: "audio/wav"
        case .caf: "audio/x-caf"
        }
    }

    public static func resolve(_ raw: String) throws -> SpeechAudioContainerFormat {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "wav":
            return .wav
        case "caf", "opus":
            return .caf
        default:
            throw SmithError(
                code: "unsupported_audio_format",
                message: "Unsupported audio format '\(raw)'. Supported formats are wav and caf (Opus).",
                exitCode: .usageError
            )
        }
    }
}

public struct SpeakReceipt: Codable, Sendable, Equatable {
    public let path: String
    public let format: String
    public let model: String
    public let voice: String
    public let durationSeconds: Double
    public let bytes: Int

    public init(
        path: String,
        format: String,
        model: String,
        voice: String,
        durationSeconds: Double,
        bytes: Int
    ) {
        self.path = path
        self.format = format
        self.model = model
        self.voice = voice
        self.durationSeconds = roundedDurationSeconds(durationSeconds)
        self.bytes = bytes
    }
}

/// One spoken reply to make: the text, how to speak it, and the audio file to write.
public struct SpeakRequest: Sendable, Equatable {
    public let text: String
    public let model: SpeechModelID
    public let voice: String?
    public let temperature: Float?
    public let format: SpeechAudioContainerFormat
    public let offline: Bool
    public let outputURL: URL

    public init(
        text: String,
        model: SpeechModelID = .standard,
        voice: String? = nil,
        temperature: Float? = nil,
        format: SpeechAudioContainerFormat = .wav,
        offline: Bool = false,
        outputURL: URL
    ) {
        self.text = text
        self.model = model
        self.voice = voice
        self.temperature = temperature
        self.format = format
        self.offline = offline
        self.outputURL = outputURL
    }
}

/// The flags `cobble speak` and `cobble-ml speak` share, so the two never drift.
public struct SpeakContractOptions: ParsableArguments {
    @Argument(help: "Text to speak.")
    public var text: String?

    @Option(help: "UTF-8 text file to speak instead of <text>.")
    public var textFile: String?

    @Option(help: "Audio file to write. Defaults to a temp file. Audio never goes to stdout.")
    public var out: String?

    @Option(help: "Voice ID. Defaults to en_us_Miles.")
    public var voice: String?

    @Option(help: "Sampling temperature (> 0). Defaults to the model pack's 0.8.")
    public var temperature: Float?

    @Option(help: "Audio container: wav (16-bit PCM) or caf (Opus). Defaults to caf for a .caf path, else wav.")
    public var format: SpeechAudioContainerFormat?

    @Flag(help: "Use only models already on disk and disable downloads.")
    public var offline = false

    public init() {}

    public func validate() throws {
        guard (text == nil) != (textFile == nil) else {
            throw ValidationError("Pass either <text> or --text-file <path>.")
        }
        if let temperature, !temperature.isFinite || temperature <= 0 {
            throw ValidationError("--temperature must be a finite number greater than 0.")
        }
    }

    /// The request these flags describe, with the text file read and paths made absolute by `resolvePath`.
    public func request(resolvePath: (String) -> String) throws -> SpeakRequest {
        let spoken: String
        if let textFile {
            spoken = try readUTF8TextFile(atPath: resolvePath(textFile))
        } else {
            spoken = text ?? ""
        }
        guard !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SmithError(code: "empty_input", message: "There is no text to speak.", exitCode: .usageError)
        }
        let resolvedFormat: SpeechAudioContainerFormat
        let outputURL: URL
        if let out {
            outputURL = URL(fileURLWithPath: resolvePath(out)).standardizedFileURL
            let inferred: SpeechAudioContainerFormat = outputURL.pathExtension.lowercased() == "caf" ? .caf : .wav
            resolvedFormat = format ?? inferred
        } else {
            resolvedFormat = format ?? .wav
            outputURL = try SpeakOutput.defaultOutputURL(format: resolvedFormat)
        }
        return SpeakRequest(
            text: spoken, model: .standard, voice: voice, temperature: temperature,
            format: resolvedFormat, offline: offline, outputURL: outputURL
        )
    }

    /// These flags as `cobble-ml speak` arguments, with paths made absolute by `resolvePath`.
    public func forwardedArguments(outputPath: String? = nil, resolvePath: (String) -> String) -> [String] {
        var arguments: [String] = []
        if let path = outputPath ?? out.map(resolvePath) {
            arguments += ["--out", path]
        }
        if let voice { arguments += ["--voice", voice] }
        if let temperature { arguments += ["--temperature", String(temperature)] }
        if let format { arguments += ["--format", format.rawValue] }
        if offline { arguments.append("--offline") }
        if let textFile { arguments += ["--text-file", resolvePath(textFile)] }
        if let text { arguments += ["--", text] }
        return arguments
    }
}

/// Writes a spoken reply to its `--out` file and describes what was written.
public enum SpeakOutput {
    /// Creates `$TMPDIR/cobble-speak` with `0700` permissions if needed and returns a timestamped output path.
    public static func defaultOutputURL(
        format: SpeechAudioContainerFormat,
        temporaryRoot: URL = FileManager.default.temporaryDirectory,
        now: Date = Date()
    ) throws -> URL {
        let directory = temporaryRoot.appendingPathComponent("cobble-speak", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw SmithError(
                code: "speak_write_failed",
                message: "Could not create \(directory.path): \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now)
        let suffix = UUID().uuidString.prefix(8).lowercased()
        return directory.appendingPathComponent("speech-\(stamp)-\(suffix).\(format.rawValue)").standardizedFileURL
    }

    /// Refuses a destination inside a protected Apple container, or one that is a directory, before any
    /// audio is made.
    public static func checkDestination(_ url: URL) throws {
        try TranscriptExporter.ensureSafeWriteDestination(url)
        try TranscriptExporter.ensureSafeWriteDestination(url.deletingLastPathComponent())
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            throw SmithError(
                code: "speak_write_failed",
                message: "Cannot write audio over the directory at \(url.path).",
                exitCode: .usageError
            )
        }
    }

    /// Writes `audio` atomically. `durationSeconds` is read back from the written file when the caller
    /// received encoded audio only.
    public static func write(
        _ audio: Data, for request: SpeakRequest, voice: String? = nil, durationSeconds: Double? = nil
    ) throws -> SpeakReceipt {
        let url = request.outputURL
        try checkDestination(url)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try audio.write(to: url, options: .atomic)
        } catch {
            throw SmithError(
                code: "speak_write_failed",
                message: "Could not write \(url.path): \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        return SpeakReceipt(
            path: url.path,
            format: request.format.rawValue,
            model: request.model.rawValue,
            voice: voice ?? request.voice ?? request.model.defaultVoice,
            durationSeconds: roundedDurationSeconds(durationSeconds ?? measuredDuration(of: url)),
            bytes: audio.count
        )
    }

    private static func measuredDuration(of url: URL) -> Double {
        guard let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0 else { return 0 }
        return Double(file.length) / file.fileFormat.sampleRate
    }
}
