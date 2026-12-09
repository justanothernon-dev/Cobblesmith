import CobbleNotes
import Foundation
import SmithCore
import Testing

@Suite("CobbleNotes Protobuf, CRDT Table, and Audio Transcript Decoding Unit Tests")
struct NotesDecodingUnitTests {
    @Test("NotesGzip inflates valid gzip payloads and enforces the decompressed-byte ceiling")
    func gzipDecompressionAndCeiling() throws {
        let payload = Array(repeating: UInt8(ascii: "A"), count: 8_192)
        let compressed = try NotesProtobufFixtures.gzipCompress(payload)
        let inflated = try NotesGzip.gunzip(compressed, maxDecompressedBytes: 16_384)
        #expect(inflated == Data(payload))

        #expect(throws: (any Error).self) {
            _ = try NotesGzip.gunzip(compressed, maxDecompressedBytes: 1_024)
        }
    }

    @Test("NotesMarkdownRenderer decodes UTF-16 formatted runs, checklists, blockquotes, and GFM tables")
    func rendersFormattedNoteStoreProtoRunsAndChecklists() throws {
        let check1 = UUID(uuidString: "11111111-1111-4111-8111-111111111111") ?? UUID()
        let check2 = UUID(uuidString: "22222222-2222-4222-8222-222222222222") ?? UUID()
        let tableID = "33333333-3333-4333-8333-333333333333"
        let tagAttID = "44444444-4444-4444-8444-444444444444"

        let zdata = try NotesProtobufFixtures.encodeNoteZData([
            SyntheticNoteRun(text: "Release Plan\n", styleType: 0),
            SyntheticNoteRun(text: "Ship ", styleType: 103, checklistUUID: check1, checked: true),
            SyntheticNoteRun(text: "core", fontWeight: 1),
            SyntheticNoteRun(text: " & "),
            SyntheticNoteRun(text: "docs", fontWeight: 2, underline: true),
            SyntheticNoteRun(text: "\n"),
            SyntheticNoteRun(text: "Verify schema\n", styleType: 103, checklistUUID: check2, checked: false),
            SyntheticNoteRun(text: "Quoted note\n", blockQuote: true),
            SyntheticNoteRun(
                text: "\u{FFFC}",
                attachment: (id: tagAttID, uti: "com.apple.notes.inlinetextattachment.hashtag")
            ),
            SyntheticNoteRun(text: "\n"),
            SyntheticNoteRun(text: "\u{FFFC}\n", attachment: (id: tableID, uti: "com.apple.notes.table"))
        ])

        let rendered = try NotesMarkdownRenderer.render(
            gzippedNoteData: zdata,
            tablesByAttachmentId: [tableID: [["Stage", "State"], ["Slice 2", "Green"]]],
            inlineHashtagsByAttachmentId: [tagAttID: "#roadmap"]
        )

        #expect(rendered.markdown.contains("# Release Plan"))
        #expect(rendered.markdown.contains("- [x] Ship **core** & *docs*"))
        #expect(rendered.markdown.contains("- [ ] Verify schema"))
        #expect(rendered.markdown.contains("> Quoted note"))
        #expect(rendered.markdown.contains("#roadmap"))
        #expect(rendered.markdown.contains("| Stage | State |"))
        #expect(rendered.markdown.contains("| Slice 2 | Green |"))
        #expect(!rendered.markdown.contains("<u>"))
        #expect(rendered.plainText.contains("Release Plan"))
        #expect(rendered.checklists.count == 2)
        #expect(rendered.checklists.first?.id == "11111111-1111-4111-8111-111111111111")
        #expect(rendered.checklists.first?.checked == true)
        #expect(rendered.checklists.last?.checked == false)
        #expect(rendered.inlineHashtags.contains("roadmap"))
    }

    @Test("NotesTableDecoder filters deleted CRDT rows, resolves duplicate column moves, and reverses RTL grids")
    func decodesCrdtTableFilteringDeletedRowsAndDuplicates() throws {
        let tableBlob = try NotesProtobufFixtures.encodeTableMergeableData(
            cells: [
                ["ColA", "ColB"],
                ["DeletedRowA", "DeletedRowB"],
                ["KeptRowA", "KeptRowB"]
            ],
            deletedRows: [1],
            duplicateFirstColumn: true,
            rightToLeft: false
        )
        let decoded = try NotesTableDecoder.decode(gzippedData: tableBlob)
        #expect(decoded.isRightToLeft == false)
        #expect(decoded.rows == [["ColA", "ColB"], ["KeptRowA", "KeptRowB"]])

        let rtlBlob = try NotesProtobufFixtures.encodeTableMergeableData(
            cells: [["First", "Second"], ["One", "Two"]],
            rightToLeft: true
        )
        let rtlDecoded = try NotesTableDecoder.decode(gzippedData: rtlBlob)
        #expect(rtlDecoded.isRightToLeft == true)
        #expect(rtlDecoded.rows == [["Second", "First"], ["Two", "One"]])
    }

    @Test("NotesAudioTranscriptDecoder decodes ICTTAudioRecording word segments and enforces the segment cap")
    func decodesAudioTranscriptSegmentsAndEnforcesCap() throws {
        let blob = NotesProtobufFixtures.encodeAudioTranscriptMergeableData(
            words: [
                SyntheticAudioWord(text: "Hello", start: 0.25, duration: 0.4, speaker: "Speaker 1"),
                SyntheticAudioWord(text: ",", start: 0.65, duration: 0.05, speaker: "Speaker 1"),
                SyntheticAudioWord(text: "team", start: 0.75, duration: 0.5, speaker: "Speaker 1"),
                SyntheticAudioWord(text: ".", start: 1.25, duration: 0.05, speaker: "Speaker 1")
            ],
            summary: "Greeting summary"
        )
        let attID = "55555555-5555-4555-8555-555555555555"
        let transcript = try NotesAudioTranscriptDecoder.decode(mergeableData: blob, attachmentId: attID)
        #expect(transcript.attachmentId == attID)
        #expect(transcript.source == "apple_notes")
        #expect(transcript.text == "Hello, team.")
        #expect(transcript.summary == "Greeting summary")
        #expect(transcript.truncated == nil)
        #expect(transcript.segments.count == 4)

        let capped = try NotesAudioTranscriptDecoder.decode(mergeableData: blob, attachmentId: attID, maxSegments: 2)
        #expect(capped.segments.count == 2)
        #expect(capped.truncated == true)
    }
}

extension NotesDecodingUnitTests {
    @Test("Decoding rejects a table with more than ten thousand logical cells")
    func oversizedTableIsRejected() throws {
        let data = try NotesProtobufFixtures.oversizedTableMergeableData()
        #expect(throws: (any Error).self) { try NotesTableDecoder.decode(gzippedData: data) }
    }
}
