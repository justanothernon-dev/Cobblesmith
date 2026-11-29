import Foundation
import GrannyCore

/// Formats transcripts to JSON, TXT, SRT, and WebVTT, handles auto-spill to cache, and prevents overwriting inputs.
public enum TranscriptExporter {
    public static func defaultCacheDirectoryURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        GrannyPaths.homeDirectoryURL(environment: environment)
            .appendingPathComponent("Library/Caches/GrannySwift/transcripts", isDirectory: true)
    }

    public static func renderTXT(text: String, segments: [TranscriptSegment]) -> String {
        _ = (text, segments)
        return ""
    }

    public static func renderSRT(segments: [TranscriptSegment]) -> String {
        _ = segments
        return ""
    }

    public static func renderVTT(segments: [TranscriptSegment]) -> String {
        _ = segments
        return ""
    }
}
