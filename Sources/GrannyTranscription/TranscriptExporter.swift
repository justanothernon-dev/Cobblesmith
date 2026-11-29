import Foundation
import GrannyCore

/// One planned export file: the format to render and the path it will be written to.
public struct ExportTarget: Sendable, Equatable {
    public let format: TranscriptExportFormat
    public let url: URL

    public init(format: TranscriptExportFormat, url: URL) {
        self.format = format
        self.url = url
    }
}

/// Formats transcripts to JSON, TXT, SRT, and WebVTT, handles auto-spill to cache, and prevents overwriting inputs.
public enum TranscriptExporter {
    static let concreteFormats: [TranscriptExportFormat] = [.json, .txt, .srt, .vtt]

    public static func defaultCacheDirectoryURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        GrannyPaths.homeDirectoryURL(environment: environment)
            .appendingPathComponent("Library/Caches/GrannySwift/transcripts", isDirectory: true)
    }

    // MARK: - Rendering

    public static func renderTXT(text: String, segments: [TranscriptSegment]) -> String {
        guard segments.contains(where: { $0.speaker != nil }) else {
            return text + "\n"
        }
        return segments.map { speakerPrefix($0) + $0.text }.joined(separator: "\n") + "\n"
    }

    public static func renderSRT(segments: [TranscriptSegment]) -> String {
        segments.enumerated().map { index, segment in
            let range = "\(timestamp(segment.start, separator: ",")) --> \(timestamp(segment.end, separator: ","))"
            return "\(index + 1)\n\(range)\n\(speakerPrefix(segment))\(segment.text)\n"
        }
        .joined(separator: "\n")
    }

    public static func renderVTT(segments: [TranscriptSegment]) -> String {
        let cues = segments.map { segment in
            let range = "\(timestamp(segment.start, separator: ".")) --> \(timestamp(segment.end, separator: "."))"
            return "\(range)\n\(speakerPrefix(segment))\(segment.text)\n"
        }
        return "WEBVTT\n\n" + cues.joined(separator: "\n")
    }

    /// Formats seconds as `HH:MM:SS<separator>mmm`, rounding to the nearest millisecond.
    static func timestamp(_ seconds: Double, separator: String) -> String {
        let totalMilliseconds = max(0, Int((seconds * 1_000).rounded()))
        let hours = totalMilliseconds / 3_600_000
        let minutes = totalMilliseconds / 60_000 % 60
        let secs = totalMilliseconds / 1_000 % 60
        let millis = totalMilliseconds % 1_000
        return String(format: "%02d:%02d:%02d%@%03d", hours, minutes, secs, separator, millis)
    }

    private static func speakerPrefix(_ segment: TranscriptSegment) -> String {
        segment.speaker.map { "[\($0)] " } ?? ""
    }

    // MARK: - Planning

    /// Validates export flag combinations and plans every output path before any ASR runs.
    /// Returns one target list per input (in input order), or nil when no file export was requested.
    public static func plan(inputs: [URL], options: TranscriptionOptions) throws -> [[ExportTarget]]? {
        try validate(inputs: inputs, options: options)
        let formats = expand(options.format ?? .json)
        let plan: [[ExportTarget]]
        if let outPath = options.outPath {
            plan = [outTargets(outPath, format: options.format ?? .json, formats: formats)]
        } else if let outDir = options.outDir {
            plan = outDirTargets(inputs: inputs, directory: URL(fileURLWithPath: outDir), formats: formats)
        } else {
            return nil
        }
        try refuseOverwrite(inputs: inputs, plan: plan, outPath: options.outPath)
        return plan
    }

    private static func validate(inputs: [URL], options: TranscriptionOptions) throws {
        if options.format != nil, options.outPath == nil, options.outDir == nil {
            throw usageError("--format requires --out or --out-dir.")
        }
        if options.outPath != nil, options.outDir != nil {
            throw usageError("--out and --out-dir cannot be used together.")
        }
        if options.outPath != nil, inputs.count > 1 {
            throw usageError("--out accepts a single input file; use --out-dir for several files.")
        }
    }

    private static func expand(_ format: TranscriptExportFormat) -> [TranscriptExportFormat] {
        format == .all ? concreteFormats : [format]
    }

    private static func outTargets(
        _ path: String,
        format: TranscriptExportFormat,
        formats: [TranscriptExportFormat]
    ) -> [ExportTarget] {
        if format == .all {
            var stem = path
            let ext = (path as NSString).pathExtension.lowercased()
            if concreteFormats.contains(where: { $0.rawValue == ext }) {
                stem = (path as NSString).deletingPathExtension
            }
            return formats.map { ExportTarget(format: $0, url: URL(fileURLWithPath: "\(stem).\($0.rawValue)")) }
        }
        let suffix = ".\(format.rawValue)"
        let resolved = path.lowercased().hasSuffix(suffix) ? path : path + suffix
        return [ExportTarget(format: format, url: URL(fileURLWithPath: resolved))]
    }

    private static func outDirTargets(
        inputs: [URL],
        directory: URL,
        formats: [TranscriptExportFormat]
    ) -> [[ExportTarget]] {
        var usedStems: Set<String> = []
        return inputs.map { input in
            let base = sanitizedStem(input)
            var stem = base
            var counter = 2
            while usedStems.contains(stem.lowercased()) {
                stem = "\(base)-\(counter)"
                counter += 1
            }
            usedStems.insert(stem.lowercased())
            return formats.map {
                ExportTarget(format: $0, url: directory.appendingPathComponent("\(stem).\($0.rawValue)"))
            }
        }
    }

    private static func refuseOverwrite(inputs: [URL], plan: [[ExportTarget]], outPath: String?) throws {
        let inputPaths = Set(inputs.map { canonicalPath($0) })
        var candidates = plan.flatMap { $0.map(\.url) }
        if let outPath {
            candidates.append(URL(fileURLWithPath: outPath))
        }
        if let clash = candidates.first(where: { inputPaths.contains(canonicalPath($0)) }) {
            throw GrannyError(
                code: "overwrite_refused",
                message: "Refusing to write \(clash.path) because it is one of the input files.",
                exitCode: .usageError,
                hint: "Choose a different --out path or --out-dir."
            )
        }
    }

    /// Resolves symlinks for existing paths; for a path that does not exist yet, resolves its parent directory.
    static func canonicalPath(_ url: URL) -> String {
        let standardized = url.standardizedFileURL
        if FileManager.default.fileExists(atPath: standardized.path) || standardized.path == "/" {
            return standardized.resolvingSymlinksInPath().path
        }
        let parent = canonicalPath(standardized.deletingLastPathComponent())
        return (parent as NSString).appendingPathComponent(standardized.lastPathComponent)
    }

    /// File-name-safe stem of an input file: letters, digits, `-`, `_` and `.` only.
    static func sanitizedStem(_ url: URL) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let raw = url.deletingPathExtension().lastPathComponent
        let mapped = String(raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        let trimmed = mapped.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return trimmed.isEmpty ? "transcript" : trimmed
    }

    // MARK: - Writing

    /// Writes the full transcript item to each target and returns the written paths in order.
    public static func write(_ item: TranscriptionResultItem, to targets: [ExportTarget]) throws -> [String] {
        try targets.map { target in
            let contents = try render(item, format: target.format)
            try writeFile(contents, to: target.url)
            return target.url.path
        }
    }

    /// Writes the full transcript item as JSON under `directory` with a unique name and returns its URL.
    public static func spill(_ item: TranscriptionResultItem, source: URL, directory: URL) throws -> URL {
        let shortID = UUID().uuidString.prefix(8).lowercased()
        let url = directory.appendingPathComponent("\(sanitizedStem(source))-\(shortID).json")
        try writeFile(try GrannyJSON.encodeToString(item) + "\n", to: url)
        return url
    }

    private static func render(_ item: TranscriptionResultItem, format: TranscriptExportFormat) throws -> String {
        let segments = item.segments ?? []
        switch format {
        case .json, .all:
            return try GrannyJSON.encodeToString(item) + "\n"
        case .txt:
            return renderTXT(text: item.text ?? "", segments: segments)
        case .srt:
            return renderSRT(segments: segments)
        case .vtt:
            return renderVTT(segments: segments)
        }
    }

    private static func writeFile(_ contents: String, to url: URL) throws {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data(contents.utf8).write(to: url, options: .atomic)
        } catch {
            throw GrannyError(
                code: "export_failed",
                message: "Could not write \(url.path): \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }

    private static func usageError(_ message: String) -> GrannyError {
        GrannyError(code: "usage_error", message: message, exitCode: .usageError)
    }
}
