// Audio recording transcript decoding adapted from sweetrb/apple-notes-mcp at
// 9afde30ad9e656059732df0fb6c9adc1482e5ee6 (MIT License, Copyright (c) 2025 Rob Sweet).
// Modified for Cobblesmith: Swift port over the shared mergeable-data object graph, gzip-or-raw input
// with a size ceiling, and a segment cap.

import Foundation

/// Decoded `ICTTAudioRecording` word-segment transcript builder.
///
/// Object graph: `ICTTAudioRecording` maps `fragments` to a list [5] of `ICTTAudioRecording.Fragment`, each
/// mapping `transcript` to an ordered set [15] of `ICTTTranscriptSegment`. A segment's `text` and `speaker`
/// are registers holding `NSString { self }`, and `timestamp` and `duration` hold `NSNumber { doubleValue }`.
/// `summary` is a register holding a note [10]. One segment is one recognized word.
public enum NotesAudioTranscriptDecoder {
    public static let defaultMaxSegments = 2_000

    private static let recordingType = "com.apple.notes.ICTTAudioRecording"
    private static let fragmentType = "com.apple.notes.ICTTAudioRecording.Fragment"
    private static let segmentType = "com.apple.notes.ICTTTranscriptSegment"
    private static let attachingPunctuation: Set<Character> = [
        ".", ",", "!", "?", ";", ":", "%", ")", "]", "}", "…", "'", "’"
    ]

    public static func decode(
        mergeableData: Data,
        attachmentId: String,
        maxSegments: Int = defaultMaxSegments
    ) throws -> NotesEmbeddedTranscript {
        let graph = try NotesMergeableGraph(data: NotesGzip.inflateIfNeeded(mergeableData))
        let recordings = graph.objects.compactMap { graph.customMap($0) }.filter { $0.type == recordingType }
        guard recordings.count == 1, let recording = recordings.first else {
            throw NotesDecodingError.unrecognized
        }
        var fragments: [[NotesEmbeddedTranscriptSegment]] = []
        if let list = graph.entry(recording.values["fragments"]) {
            guard let items = list.message(5) else { throw NotesDecodingError.unrecognized }
            for item in items.messages(1) {
                fragments.append(try segments(ofFragment: item.message(2), in: graph))
            }
        }
        let all = fragments.flatMap { $0 }
        let cap = max(0, maxSegments)
        return NotesEmbeddedTranscript(
            attachmentId: attachmentId,
            text: fragments.map { joinWords($0.map(\.text)) }.filter { !$0.isEmpty }.joined(separator: "\n\n"),
            summary: noteText(recording.values["summary"], in: graph),
            truncated: all.count > cap,
            segments: Array(all.prefix(cap))
        )
    }

    /// Joins word segments into readable text: spaces between words, none before punctuation.
    static func joinWords(_ words: [String]) -> String {
        var joined = ""
        for word in words where !word.isEmpty {
            let attaches = joined.isEmpty || joined.last?.isWhitespace == true
                || word.first?.isWhitespace == true || word.first.map(attachingPunctuation.contains) == true
            joined += (attaches ? "" : " ") + word
        }
        return joined.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func segments(
        ofFragment reference: NotesProtoMessage?, in graph: NotesMergeableGraph
    ) throws -> [NotesEmbeddedTranscriptSegment] {
        guard let fragment = graph.customMap(graph.entry(reference)), fragment.type == fragmentType else {
            throw NotesDecodingError.unrecognized
        }
        guard let transcript = fragment.values["transcript"] else { return [] }
        guard let orderedSet = graph.entry(transcript)?.message(15), let ordering = orderedSet.message(1) else {
            throw NotesDecodingError.unrecognized
        }
        // Dictionary: NSUUID key object -> segment object.
        var segmentBySlot: [Int: NotesProtoMessage] = [:]
        for element in orderedSet.message(2)?.messages(1) ?? [] {
            let key = graph.customMap(graph.entry(element.message(1)))
            guard let slot = key?.values["UUIDIndex"]?.integer(2), let segment = graph.entry(element.message(2)) else {
                throw NotesDecodingError.unrecognized
            }
            segmentBySlot[slot] = segment
        }
        var slotByUUID: [Data: Int] = [:]
        for (slot, uuid) in graph.uuids.enumerated() where slotByUUID[uuid] == nil {
            slotByUUID[uuid] = slot
        }
        // Ordering array: index and UUID pairs, stored sorted and sorted again defensively.
        let pairs = ordering.messages(2).sorted { ($0.integer(1) ?? 0) < ($1.integer(1) ?? 0) }
        return try pairs.map { pair in
            guard let uuid = pair.bytes(2), let slot = slotByUUID[uuid], let object = segmentBySlot[slot] else {
                throw NotesDecodingError.unrecognized
            }
            return try segment(object, in: graph)
        }
    }

    private static func segment(
        _ object: NotesProtoMessage, in graph: NotesMergeableGraph
    ) throws -> NotesEmbeddedTranscriptSegment {
        guard let map = graph.customMap(object), map.type == segmentType,
              let text = primitive(map.values["text"], in: graph)?.string(4) else {
            throw NotesDecodingError.unrecognized
        }
        let speaker = primitive(map.values["speaker"], in: graph)?.string(4)
        return NotesEmbeddedTranscriptSegment(
            text: text,
            start: primitive(map.values["timestamp"], in: graph)?.double(3),
            duration: primitive(map.values["duration"], in: graph)?.double(3),
            speaker: speaker.flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    /// Follows a register-latest (entry field 1) to the object its value points to.
    private static func registerTarget(
        _ reference: NotesProtoMessage?, in graph: NotesMergeableGraph
    ) -> NotesProtoMessage? {
        graph.entry(graph.entry(reference)?.message(1)?.message(2))
    }

    /// The value message of a register holding an `NSString` (`self`) or `NSNumber` (`doubleValue`).
    private static func primitive(
        _ reference: NotesProtoMessage?, in graph: NotesMergeableGraph
    ) -> NotesProtoMessage? {
        let values = graph.customMap(registerTarget(reference, in: graph))?.values
        return values?["self"] ?? values?["doubleValue"]
    }

    /// The text of a register holding a note (entry field 10).
    private static func noteText(_ reference: NotesProtoMessage?, in graph: NotesMergeableGraph) -> String? {
        guard let note = registerTarget(reference, in: graph)?.message(10) else { return nil }
        let text = (note.string(2) ?? "").trimmingCharacters(in: .newlines)
        return text.isEmpty ? nil : text
    }
}
