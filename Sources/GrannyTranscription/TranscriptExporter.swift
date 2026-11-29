import Darwin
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
    private static let maxSpillStemLength = 64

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
            let escapedText = escapeVTTCueText(speakerPrefix(segment) + segment.text)
            return "\(range)\n\(escapedText)\n"
        }
        return "WEBVTT\n\n" + cues.joined(separator: "\n")
    }

    private static func escapeVTTCueText(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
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

    // MARK: - Planning & Protection
}

extension TranscriptExporter {

    /// Validates export flag combinations and plans every output path before any ASR runs.
    /// Returns one target list per input (in input order), or nil when no file export was requested.
    public static func plan(
        inputs: [URL],
        options: TranscriptionOptions,
        protectedRoots: [URL] = []
    ) throws -> [[ExportTarget]]? {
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
        for target in plan.flatMap({ $0 }) {
            try ensureSafeWriteDestination(target.url, protectedRoots: protectedRoots)
        }
        return plan
    }

    /// Refuses writing inside Apple Group Containers or any protected library root (symlinks resolved).
    public static func ensureSafeWriteDestination(
        _ destination: URL,
        protectedRoots: [URL] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws {
        let roots = appleGroupContainerRoots(environment: environment) + protectedRoots
        let resolvedDestination = canonicalPath(destination)
        for root in roots {
            let resolvedRoot = canonicalPath(root)
            if resolvedDestination == resolvedRoot || resolvedDestination.hasPrefix(resolvedRoot + "/") {
                throw GrannyError(
                    code: "overwrite_refused",
                    message: "Refusing to write inside protected container or library at \(destination.path).",
                    exitCode: .usageError,
                    hint: "Choose a destination outside Apple Group Containers and the Voice Memos library."
                )
            }
        }
    }

    private static func appleGroupContainerRoots(environment: [String: String]) -> [URL] {
        var homes: [URL] = [GrannyPaths.homeDirectoryURL(environment: environment)]
        if let pwDir = getpwuid(getuid())?.pointee.pw_dir {
            homes.append(URL(fileURLWithPath: String(cString: pwDir), isDirectory: true))
        }
        var seen: Set<String> = []
        return homes.compactMap { home in
            let container = home.appendingPathComponent("Library/Group Containers", isDirectory: true)
            let key = container.standardizedFileURL.path
            guard seen.insert(key).inserted else { return nil }
            return container
        }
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

    /// Resolves symlinks for existing and dangling paths; for non-existent leaves, resolves the parent chain.
    static func canonicalPath(_ url: URL, depth: Int = 0) -> String {
        let standardized = url.standardizedFileURL
        let path = standardized.path
        if path == "/" || depth >= 32 { return path }
        if FileManager.default.fileExists(atPath: path) { return standardized.resolvingSymlinksInPath().path }
        if let linkTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
            let resolved = URL(fileURLWithPath: linkTarget, relativeTo: standardized.deletingLastPathComponent())
            return canonicalPath(resolved, depth: depth + 1)
        }
        let parent = canonicalPath(standardized.deletingLastPathComponent(), depth: depth + 1)
        return (parent as NSString).appendingPathComponent(standardized.lastPathComponent)
    }

    /// File-name-safe ASCII stem of an input file: ASCII letters, digits, `-`, `_`, and `.` only.
    static func sanitizedStem(_ url: URL) -> String {
        let raw = url.deletingPathExtension().lastPathComponent
        let mapped = String(raw.unicodeScalars.map { scalar -> Character in
            let code = scalar.value
            let isASCII = (code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122)
            return (isASCII || scalar == "-" || scalar == "_" || scalar == ".") ? Character(scalar) : "-"
        })
        let trimmed = mapped.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return trimmed.isEmpty ? "transcript" : trimmed
    }

    // MARK: - Writing

    struct StagedExport {
        let temp: URL
        let destination: URL
    }

    private struct CommittedExport {
        let destination: URL
        let backup: URL?
    }

    /// Writes the full transcript item to each target, staging temp files and backing up pre-existing targets
    /// so any failure restores pre-existing files intact and removes newly written partial outputs.
    public static func write(
        _ item: TranscriptionResultItem,
        to targets: [ExportTarget],
        protectedRoots: [URL] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> [String] {
        var staged: [StagedExport] = []
        do {
            for target in targets {
                let entry = try stageTarget(
                    target, item: item, protectedRoots: protectedRoots, environment: environment
                )
                staged.append(entry)
            }
            try commitStagedExports(staged)
            return targets.map(\.url.path)
        } catch let error as GrannyError {
            for entry in staged { try? FileManager.default.removeItem(at: entry.temp) }
            throw error
        } catch {
            for entry in staged { try? FileManager.default.removeItem(at: entry.temp) }
            throw GrannyError(
                code: "export_failed",
                message: "Could not write export files: \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }

    private static func stageTarget(
        _ target: ExportTarget,
        item: TranscriptionResultItem,
        protectedRoots: [URL],
        environment: [String: String]
    ) throws -> StagedExport {
        try ensureSafeWriteDestination(target.url, protectedRoots: protectedRoots, environment: environment)
        try ensureSafeWriteDestination(
            target.url.deletingLastPathComponent(), protectedRoots: protectedRoots, environment: environment
        )
        let resolvedDestination = URL(fileURLWithPath: canonicalPath(target.url))
        let stagingParent = resolvedDestination.deletingLastPathComponent()
        try ensureSafeWriteDestination(stagingParent, protectedRoots: protectedRoots, environment: environment)

        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: resolvedDestination.path, isDirectory: &isDir), isDir.boolValue {
            throw GrannyError(
                code: "export_failed",
                message: "Cannot overwrite directory at \(target.url.path).",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        let contents = try render(item, format: target.format)
        try FileManager.default.createDirectory(at: stagingParent, withIntermediateDirectories: true)
        let tempURL = stagingParent.appendingPathComponent(".granny-export-\(UUID().uuidString).tmp")
        try Data(contents.utf8).write(to: tempURL, options: .withoutOverwriting)
        return StagedExport(temp: tempURL, destination: resolvedDestination)
    }

    static func commitStagedExports(_ staged: [StagedExport]) throws {
        let files = FileManager.default
        var committed: [CommittedExport] = []
        do {
            for entry in staged {
                var backup: URL?
                if files.fileExists(atPath: entry.destination.path) {
                    let backupURL = entry.destination.deletingLastPathComponent()
                        .appendingPathComponent(".granny-backup-\(UUID().uuidString).tmp")
                    try files.moveItem(at: entry.destination, to: backupURL)
                    backup = backupURL
                }
                do {
                    try files.moveItem(at: entry.temp, to: entry.destination)
                    committed.append(CommittedExport(destination: entry.destination, backup: backup))
                } catch {
                    if let backup {
                        try? files.moveItem(at: backup, to: entry.destination)
                    }
                    throw error
                }
            }
            for entry in committed {
                if let backup = entry.backup {
                    try? files.removeItem(at: backup)
                }
            }
        } catch {
            for entry in committed.reversed() {
                try? files.removeItem(at: entry.destination)
                if let backup = entry.backup {
                    try? files.moveItem(at: backup, to: entry.destination)
                }
            }
            throw error
        }
    }

    /// Writes the full transcript item as JSON under `directory` with a collision-free unique name.
    public static func spill(
        _ item: TranscriptionResultItem,
        source: URL,
        directory: URL,
        protectedRoots: [URL] = []
    ) throws -> URL {
        let stem = String(sanitizedStem(source).prefix(maxSpillStemLength))
        let uniqueID = UUID().uuidString.lowercased()
        let url = directory.appendingPathComponent("\(stem)-\(uniqueID).json")
        try ensureSafeWriteDestination(url, protectedRoots: protectedRoots)
        let json = try encodeItemJSON(item) + "\n"
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(json.utf8).write(to: url, options: .withoutOverwriting)
        } catch {
            throw GrannyError(
                code: "export_failed",
                message: "Could not write \(url.path): \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        return url
    }

    private static func encodeItemJSON(_ item: TranscriptionResultItem) throws -> String {
        var emptyKeys: Set<String> = ["text", "segments"]
        if item.words != nil {
            emptyKeys.insert("words")
        }
        return try GrannyJSON.encodeToString(item, preservingEmptyFor: emptyKeys)
    }

    private static func render(_ item: TranscriptionResultItem, format: TranscriptExportFormat) throws -> String {
        let segments = item.segments ?? []
        switch format {
        case .json, .all:
            return try encodeItemJSON(item) + "\n"
        case .txt:
            return renderTXT(text: item.text ?? "", segments: segments)
        case .srt:
            return renderSRT(segments: segments)
        case .vtt:
            return renderVTT(segments: segments)
        }
    }

    private static func usageError(_ message: String) -> GrannyError {
        GrannyError(code: "usage_error", message: message, exitCode: .usageError)
    }
}
