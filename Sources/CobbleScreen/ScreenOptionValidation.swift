import Foundation
import SmithCore
import UniformTypeIdentifiers

package enum ScreenOptionValidation {
    static func usage(_ message: String) -> SmithError {
        SmithError(code: "usage_error", message: message, exitCode: .usageError)
    }

    package static func crop(_ value: String) throws -> ScreenRect {
        let fields = value.split(separator: ",", omittingEmptySubsequences: false)
        let numbers = fields.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard fields.count == 4, numbers.count == 4 else { throw usage("--crop expects x,y,width,height.") }
        let rect = ScreenRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        try validateCrop(rect)
        return rect
    }

    static func validateCrop(_ rect: ScreenRect) throws {
        guard [rect.x, rect.y, rect.width, rect.height].allSatisfy(\.isFinite),
              rect.x >= 0, rect.y >= 0, rect.width > 0, rect.height > 0 else {
            throw usage("--crop requires a nonnegative origin and positive, finite dimensions.")
        }
    }

    package static func targetQuery(windowId: UInt32?, app: String?, title: String?) throws -> ScreenTargetQuery {
        if let windowId {
            guard app == nil, title == nil else {
                throw usage("Pass either a window ID or --app, not both.")
            }
            guard windowId > 0 else { throw usage("Provide a positive window ID.") }
            return .windowId(windowId)
        }
        guard let app else {
            if title != nil { throw usage("--title requires --app.") }
            throw usage("Pass a window ID or --app.")
        }
        let trimmedApp = app.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedApp.isEmpty else { throw usage("--app must not be blank.") }
        if let title {
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTitle.isEmpty else { throw usage("--title must not be blank.") }
            return .app(trimmedApp, title: trimmedTitle)
        }
        return .app(trimmedApp, title: nil)
    }

    package static func validateTarget(_ target: ScreenTargetQuery) throws {
        switch target {
        case .windowId(let windowId):
            guard windowId > 0 else { throw usage("Provide a positive window ID.") }
        case .app(let app, let title):
            guard !app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw usage("--app must not be blank.")
            }
            if let title, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw usage("--title must not be blank.")
            }
        }
    }

    // swiftlint:disable:next function_parameter_count
    package static func validateCapture(
        target: ScreenTargetQuery, out: String?, format: ScreenImageFormat, options: ScreenCaptureRenderOptions,
        extract: Bool, wrap: Bool
    ) throws {
        try validateTarget(target)
        guard (256...4096).contains(options.maxDimension) else { throw usage("--max-dimension must be 256...4096.") }
        guard !wrap || extract else { throw usage("--wrap-untrusted cannot be used with --no-ocr.") }
        if let out {
            try validateCaptureOutputPath(out, expectedType: format.uniformType, formatName: format.rawValue)
        }
        if let crop = options.crop { try validateCrop(crop) }
    }

    /// Accepts either a directory path or a file path whose extension matches the requested format.
    static func validateCaptureOutputPath(_ out: String, expectedType: UTType, formatName: String) throws {
        guard !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw usage("--out requires a file or directory path.")
        }
        if out.hasSuffix("/") { return }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: out, isDirectory: &isDirectory), isDirectory.boolValue {
            return
        }
        try validateOutputPath(out, expectedType: expectedType, formatName: formatName)
    }

    /// Requires a file path whose extension, when the system knows it, names the requested format.
    static func validateOutputPath(_ out: String, expectedType: UTType, formatName: String) throws {
        guard !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !out.hasSuffix("/") else {
            throw usage("--out requires a file path.")
        }
        let suffix = (out as NSString).pathExtension.lowercased()
        if !suffix.isEmpty, let type = UTType(filenameExtension: suffix), type.isDeclared, type != expectedType {
            throw usage("--out extension must match the \(formatName) format.")
        }
    }

    package static func validateLimit(_ limit: Int) throws {
        guard (1...200).contains(limit) else { throw usage("--limit must be 1...200.") }
    }
}

package enum ScreenOutputPaths {
    static func defaultDirectory(temporaryDirectoryURL: URL, homeDirectoryURL: URL) throws -> URL {
        let directory = temporaryDirectoryURL.appendingPathComponent("cobble-screen", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        return try SmithPathSafety.validatedOutputDirectory(
            directory.path, context: .init(homeDirectories: [homeDirectoryURL])
        )
    }

    static func windowFilename(
        appName: String, windowId: UInt32, extension fileExtension: String, now: Date = Date()
    ) -> String {
        let sanitized = sanitizedAppName(appName)
        return "\(sanitized)-\(windowId)-\(timestamp(now)).\(fileExtension)"
    }

    static func replayFilename(extension fileExtension: String = "mp4", now: Date = Date()) -> String {
        "replay-\(timestamp(now)).\(fileExtension)"
    }

    static func sanitizedAppName(_ appName: String) -> String {
        let folded = appName.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : "-"
        }
        let collapsed = String(folded)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        guard !collapsed.isEmpty else { return "window" }
        return String(collapsed.prefix(40))
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmssSSS"
        return formatter.string(from: date)
    }
}

package enum ScreenCaptureGeometry {
    /// Pixel size for a source measured in points: native density, scaled down to fit `maxDimension`.
    /// `evenAlign` rounds each side down to the even number video encoders require.
    package static func outputSize(
        sourceSize: CGSize, pixelScale: Double, maxDimension: Int, evenAlign: Bool
    ) -> (width: Int, height: Int) {
        let longest = max(sourceSize.width, sourceSize.height, 1)
        let scale = min(max(pixelScale, 1), Double(maxDimension) / longest)
        func pixels(_ points: Double) -> Int {
            let scaled = points * scale
            return evenAlign ? max(2, Int(floor(scaled)) & ~1) : max(1, Int(scaled.rounded()))
        }
        return (pixels(sourceSize.width), pixels(sourceSize.height))
    }
}
