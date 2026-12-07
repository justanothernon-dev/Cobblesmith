import Darwin
import Foundation
import SmithCore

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
        SmithPaths.homeDirectoryURL(environment: environment)
            .appendingPathComponent("Library/Caches/Cobblesmith/transcripts", isDirectory: true)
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
        let roots = appleProtectedLibraryRoots(environment: environment) + protectedRoots
        let resolvedDestination = try canonicalPath(destination)
        for root in roots {
            let resolvedRoot = try canonicalPath(root)
            if resolvedDestination == resolvedRoot || resolvedDestination.hasPrefix(resolvedRoot + "/") {
                throw SmithError(
                    code: "overwrite_refused",
                    message: "Refusing to write inside protected container or library at \(destination.path).",
                    exitCode: .usageError,
                    hint: "Choose a destination outside Apple Group Containers and Apple app library folders."
                )
            }
        }
    }

    private static func appleProtectedLibraryRoots(environment: [String: String]) -> [URL] {
        var homes: [URL] = [SmithPaths.homeDirectoryURL(environment: environment)]
        if let pwDir = getpwuid(getuid())?.pointee.pw_dir {
            homes.append(URL(fileURLWithPath: String(cString: pwDir), isDirectory: true))
        }
        let subpaths = [
            "Library/Group Containers", "Library/Mail", "Library/Messages",
            "Library/Calendars", "Library/Photos", "Library/Application Support/AddressBook"
        ]
        var seen: Set<String> = []
        return homes.flatMap { home in
            subpaths.compactMap { subpath in
                let root = home.appendingPathComponent(subpath, isDirectory: true)
                return seen.insert(root.standardizedFileURL.path).inserted ? root : nil
            }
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
        let inputPaths = Set(try inputs.map { try canonicalPath($0) })
        var candidates = plan.flatMap { $0.map(\.url) }
        if let outPath {
            candidates.append(URL(fileURLWithPath: outPath))
        }
        var seenPlanned: Set<String> = []
        for target in plan.flatMap({ $0 }) {
            let resolved = try canonicalPath(target.url)
            guard seenPlanned.insert(resolved).inserted else {
                throw SmithError(
                    code: "overwrite_refused",
                    message: "Multiple export targets resolve to the same destination at \(target.url.path).",
                    exitCode: .usageError,
                    hint: "Choose distinct output paths that do not symlink to the same file."
                )
            }
        }
        if let clash = try candidates.first(where: { inputPaths.contains(try canonicalPath($0)) }) {
            throw SmithError(
                code: "overwrite_refused",
                message: "Refusing to write \(clash.path) because it is one of the input files.",
                exitCode: .usageError,
                hint: "Choose a different --out path or --out-dir."
            )
        }
    }

    /// Resolves symlinks for existing and dangling paths; fails closed when symlink depth exceeds the limit.
    static func canonicalPath(_ url: URL, depth: Int = 0) throws -> String {
        let standardized = url.standardizedFileURL
        let path = standardized.path
        guard depth < 32 else {
            throw SmithError(
                code: "overwrite_refused",
                message: "Refusing destination with excessive symlink depth at \(url.path).",
                exitCode: .usageError,
                hint: "Use a direct destination path without circular or deeply chained symlinks."
            )
        }
        if path == "/" { return path }
        if FileManager.default.fileExists(atPath: path) { return standardized.resolvingSymlinksInPath().path }
        if let linkTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
            let resolved = URL(fileURLWithPath: linkTarget, relativeTo: standardized.deletingLastPathComponent())
            return try canonicalPath(resolved, depth: depth + 1)
        }
        let parentURL = standardized.deletingLastPathComponent()
        if parentURL.path == path { return path }
        let parent = try canonicalPath(parentURL, depth: depth)
        return (parent as NSString).appendingPathComponent(standardized.lastPathComponent)
    }

    /// File-name-safe stem preserving Unicode letters and digits while replacing punctuation and spaces.
    static func sanitizedStem(_ url: URL) -> String {
        let raw = url.deletingPathExtension().lastPathComponent
        let allowed = CharacterSet.alphanumerics
        let mapped = String(raw.unicodeScalars.map { scalar -> Character in
            (allowed.contains(scalar) || scalar == "-" || scalar == "_" || scalar == ".") ? Character(scalar) : "-"
        })
        let trimmed = mapped.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return trimmed.isEmpty ? "transcript" : trimmed
    }

    /// Clamps a string to at most `maxBytes` UTF-8 bytes without splitting any extended grapheme cluster.
    static func clampedUTF8Prefix(_ value: String, maxBytes: Int) -> String {
        var result = ""
        var byteCount = 0
        for character in value {
            let size = character.utf8.count
            if byteCount + size > maxBytes { break }
            result.append(character)
            byteCount += size
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return trimmed.isEmpty ? "transcript" : trimmed
    }

    // MARK: - Writing

    /// Writes the full transcript item to each target, staging temp files and backing up pre-existing targets
    /// via hardlinks so any failure restores only files owned by this commit.
    public static func write(
        _ item: TranscriptionResultItem,
        to targets: [ExportTarget],
        protectedRoots: [URL] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> [String] {
        var staged: [TranscriptExportCommitter.StagedFile] = []
        var seenDestinations: Set<String> = []
        do {
            for target in targets {
                let resolved = try canonicalPath(target.url)
                guard seenDestinations.insert(resolved).inserted else {
                    throw SmithError(
                        code: "overwrite_refused",
                        message: "Multiple export targets resolve to the same destination at \(target.url.path).",
                        exitCode: .usageError,
                        hint: "Choose distinct output paths that do not symlink to the same file."
                    )
                }
            }
            for target in targets {
                let entry = try stageTarget(
                    target, item: item, protectedRoots: protectedRoots, environment: environment
                )
                staged.append(entry)
            }
            try TranscriptExportCommitter.commit(staged)
            return targets.map(\.url.path)
        } catch let error as SmithError {
            for entry in staged { try? FileManager.default.removeItem(at: entry.temp) }
            throw error
        } catch {
            for entry in staged { try? FileManager.default.removeItem(at: entry.temp) }
            throw SmithError(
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
    ) throws -> TranscriptExportCommitter.StagedFile {
        try ensureSafeWriteDestination(target.url, protectedRoots: protectedRoots, environment: environment)
        try ensureSafeWriteDestination(
            target.url.deletingLastPathComponent(), protectedRoots: protectedRoots, environment: environment
        )
        let resolvedDestination = URL(fileURLWithPath: try canonicalPath(target.url))
        let stagingParent = resolvedDestination.deletingLastPathComponent()
        try ensureSafeWriteDestination(stagingParent, protectedRoots: protectedRoots, environment: environment)

        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: resolvedDestination.path, isDirectory: &isDir), isDir.boolValue {
            throw SmithError(
                code: "export_failed",
                message: "Cannot overwrite directory at \(target.url.path).",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        let contents = try render(item, format: target.format)
        try FileManager.default.createDirectory(at: stagingParent, withIntermediateDirectories: true)
        let tempURL = stagingParent.appendingPathComponent(".cobble-export-\(UUID().uuidString).tmp")
        try contents.write(to: tempURL, options: .withoutOverwriting)
        return TranscriptExportCommitter.StagedFile(temp: tempURL, destination: resolvedDestination)
    }

    /// Writes the full transcript item as JSON under `directory` with a collision-free unique name.
    public static func spill(
        _ item: TranscriptionResultItem,
        source: URL,
        directory: URL,
        protectedRoots: [URL] = []
    ) throws -> URL {
        let stem = clampedUTF8Prefix(sanitizedStem(source), maxBytes: maxSpillStemLength)
        let uniqueID = UUID().uuidString.lowercased()
        let url = directory.appendingPathComponent("\(stem)-\(uniqueID).json")
        try ensureSafeWriteDestination(url, protectedRoots: protectedRoots)
        let json = try encodeItemJSON(item)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try json.write(to: url, options: .withoutOverwriting)
        } catch {
            throw SmithError(
                code: "export_failed",
                message: "Could not write \(url.path): \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        return url
    }

    private static func encodeItemJSON(_ item: TranscriptionResultItem) throws -> Data {
        try SmithRenderer.makeEncoder().encode(item) + Data("\n".utf8)
    }

    private static func render(_ item: TranscriptionResultItem, format: TranscriptExportFormat) throws -> Data {
        let segments = item.segments ?? []
        switch format {
        case .json, .all:
            return try encodeItemJSON(item)
        case .txt:
            return Data(renderTXT(text: item.text ?? "", segments: segments).utf8)
        case .srt:
            return Data(renderSRT(segments: segments).utf8)
        case .vtt:
            return Data(renderVTT(segments: segments).utf8)
        }
    }

    private static func usageError(_ message: String) -> SmithError {
        SmithError(code: "usage_error", message: message, exitCode: .usageError)
    }
}
