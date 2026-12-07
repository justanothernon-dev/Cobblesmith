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
        throw PhoneErrors.transcriptDecodeFailed(id: id)
    }
}
