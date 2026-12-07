import Foundation
import SmithCore

/// Raw decoded transcript payload returned by `VoicemailTranscriptDecoder` before view projection or fencing.
public struct DecodedVoicemailTranscript: Sendable, Equatable {
    public let text: String
    public let confidence: Double?
    public let segments: [VoicemailTranscriptSegment]
    public let segmentsTruncated: Bool

    public init(
        text: String,
        confidence: Double?,
        segments: [VoicemailTranscriptSegment],
        segmentsTruncated: Bool
    ) {
        self.text = text
        self.confidence = confidence
        self.segments = segments
        self.segmentsTruncated = segmentsTruncated
    }
}

/// Decodes `ZTRANSCRIPT` `NSKeyedArchiver` plists (`VMVoicemailTranscript` dicts and `TUCaption` arrays).
public enum VoicemailTranscriptDecoder {
    public static let maxSegments = VoicemailSchemaConstants.maxSegments

    public static func decode(data: Data, id: String) throws -> DecodedVoicemailTranscript {
        // Every archive failure (invalid plist, cycle, depth > 32, unknown shape) is one typed error.
        guard let root = try? SmithPropertyArchive.decodeRootObject(from: data) else {
            throw PhoneErrors.transcriptDecodeFailed(id: id)
        }
        if let dictionary = root as? [String: Any] {
            let rawSegments = dictionary["segments"] as? [Any]
            let text = dictionary["transcriptionString"] as? String
            guard text != nil || rawSegments != nil else { throw PhoneErrors.transcriptDecodeFailed(id: id) }
            let (segments, truncated) = try self.segments(from: rawSegments ?? [], id: id)
            if text == nil, let rawSegments, !rawSegments.isEmpty, segments.isEmpty {
                throw PhoneErrors.transcriptDecodeFailed(id: id)
            }
            return DecodedVoicemailTranscript(
                text: text ?? joined(rawSegments ?? []),
                confidence: try number(dictionary["confidence"], id: id),
                segments: segments,
                segmentsTruncated: truncated
            )
        }
        if let array = root as? [Any] {
            let (segments, truncated) = try self.segments(from: array, id: id)
            guard !segments.isEmpty || array.isEmpty else { throw PhoneErrors.transcriptDecodeFailed(id: id) }
            return DecodedVoicemailTranscript(
                text: joined(array), confidence: nil, segments: segments, segmentsTruncated: truncated
            )
        }
        throw PhoneErrors.transcriptDecodeFailed(id: id)
    }

    private static func segmentText(_ value: Any) -> String? {
        guard let fields = value as? [String: Any] else { return nil }
        return (fields["substring"] as? String) ?? (fields["text"] as? String)
    }

    private static func segments(from raw: [Any], id: String) throws -> ([VoicemailTranscriptSegment], Bool) {
        var segments: [VoicemailTranscriptSegment] = []
        var truncated = false
        for value in raw {
            guard let text = segmentText(value) else { continue }
            guard segments.count < maxSegments else {
                truncated = true
                break
            }
            let confidence = try number((value as? [String: Any])?["confidence"], id: id)
            segments.append(VoicemailTranscriptSegment(text: text, confidence: confidence))
        }
        return (segments, truncated)
    }

    private static func joined(_ raw: [Any]) -> String {
        raw.compactMap(segmentText).joined(separator: " ")
    }

    private static func number(_ value: Any?, id: String) throws -> Double? {
        guard let numeric = value as? NSNumber else { return nil }
        let double = numeric.doubleValue
        guard double.isFinite else { throw PhoneErrors.transcriptDecodeFailed(id: id) }
        return double
    }
}
