import CobblePhone
import Foundation
import SmithCore
import Testing

@Suite("VoicemailTranscriptDecoder Archive, Segment Cap, and Error Tests")
struct VoicemailTranscriptDecoderTests {
    private static let sampleID = "A1B2C3D4-E5F6-4789-ABCD-0123456789AB"

    @Test("S-10: Decodes carrier VMVoicemailTranscript dictionary and FaceTime TUCaption array archives")
    func decodesCarrierDictionaryAndFaceTimeCaptionArray() throws {
        let carrierBlob = try VoicemailArchiveFixtures.carrierArchive(
            text: "Call back & confirm.",
            confidence: 0.94,
            segments: [("Call back", 0.95), ("& confirm.", 0.93)]
        )
        let carrier = try VoicemailTranscriptDecoder.decode(data: carrierBlob, id: Self.sampleID)
        #expect(carrier.text == "Call back & confirm.")
        #expect(carrier.confidence == 0.94)
        #expect(carrier.segments.count == 2)
        #expect(carrier.segments[0].text == "Call back")
        #expect(carrier.segmentsTruncated == false)

        let ftBlob = try VoicemailArchiveFixtures.faceTimeCaptionArrayArchive(
            segments: [("Checking in", 0.9), ("about tomorrow.", 0.85)]
        )
        let faceTime = try VoicemailTranscriptDecoder.decode(data: ftBlob, id: Self.sampleID)
        #expect(faceTime.text.contains("Checking in"))
        #expect(faceTime.text.contains("about tomorrow."))
        #expect(faceTime.segments.count == 2)
        #expect(faceTime.segmentsTruncated == false)
    }

    @Test("S-10: Caps decoded segments at 2,000 and rejects corrupt, cyclic, or depth > 32 archives")
    func enforcesSegmentCapAndRejectsMalformedArchives() throws {
        let manySegments = (0..<2_050).map { ("word-\($0)", 0.9) }
        let hugeBlob = try VoicemailArchiveFixtures.carrierArchive(
            text: "Oversized transcript",
            confidence: 0.9,
            segments: manySegments
        )
        let capped = try VoicemailTranscriptDecoder.decode(data: hugeBlob, id: Self.sampleID)
        #expect(capped.segments.count == 2_000)
        #expect(capped.segmentsTruncated == true)

        let badBlobs = [
            Data("not-a-plist".utf8),
            try VoicemailArchiveFixtures.cyclicArchive(),
            try VoicemailArchiveFixtures.deepArchive(levels: 40)
        ]
        for bad in badBlobs {
            do {
                _ = try VoicemailTranscriptDecoder.decode(data: bad, id: Self.sampleID)
                Issue.record("Expected transcript_decode_failed")
            } catch let error as SmithError {
                #expect(error.code == "transcript_decode_failed")
                #expect(error.exitCode == .runtimeOrUncertainFailure)
                #expect(error.retrySafe == false)
            }
        }
    }
}
