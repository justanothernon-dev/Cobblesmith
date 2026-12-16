import Foundation
import SmithCore

/// Decoded plain-text Apple Voicemail **Embedded Transcript** before fencing.
public struct DecodedVoicemailTranscript: Sendable, Equatable {
    public let text: String

    public init(text: String) {
        self.text = text
    }
}

/// Decodes `ZTRANSCRIPT` `NSKeyedArchiver` plists (`VMVoicemailTranscript` dicts and `TUCaption` arrays) into text.
public enum VoicemailTranscriptDecoder {
    public static func decode(data: Data, id: String) throws -> DecodedVoicemailTranscript {
        // Every archive failure (invalid plist, cycle, depth > 32, unknown shape) is one typed error.
        guard let root = try? SmithPropertyArchive.decodeRootObject(from: data) else {
            throw PhoneErrors.transcriptDecodeFailed(id: id)
        }
        if let dictionary = root as? [String: Any] {
            if let text = dictionary["transcriptionString"] as? String {
                return DecodedVoicemailTranscript(text: text)
            }
            guard let rawSegments = dictionary["segments"] as? [Any] else {
                throw PhoneErrors.transcriptDecodeFailed(id: id)
            }
            let texts = rawSegments.compactMap(segmentText)
            if !rawSegments.isEmpty, texts.isEmpty {
                throw PhoneErrors.transcriptDecodeFailed(id: id)
            }
            return DecodedVoicemailTranscript(text: texts.joined(separator: " "))
        }
        if let array = root as? [Any] {
            let texts = array.compactMap(segmentText)
            guard !texts.isEmpty || array.isEmpty else {
                throw PhoneErrors.transcriptDecodeFailed(id: id)
            }
            return DecodedVoicemailTranscript(text: texts.joined(separator: " "))
        }
        throw PhoneErrors.transcriptDecodeFailed(id: id)
    }

    private static func segmentText(_ value: Any) -> String? {
        guard let fields = value as? [String: Any] else { return nil }
        return (fields["substring"] as? String) ?? (fields["text"] as? String)
    }
}
