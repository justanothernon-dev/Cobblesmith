import Foundation
import NaturalLanguage
import SmithMLContract

/// One chronological Message line inside a Conversation, used for session-slice chunking before plaintext is dropped.
public struct SemanticMessageLine: Sendable, Equatable {
    public let speaker: String
    public let text: String
    public let timestamp: Int64

    public init(speaker: String, text: String, timestamp: Int64) {
        self.speaker = speaker
        self.text = text
        self.timestamp = timestamp
    }
}

/// Timed transcript segment (offsets in whole seconds from a recording's start) for Voice Memo slicing.
public struct SemanticTimedSegment: Sendable, Equatable {
    public let startOffset: Int64
    public let endOffset: Int64
    public let text: String

    public init(startOffset: Int64, endOffset: Int64, text: String) {
        self.startOffset = startOffset
        self.endOffset = endOffset
        self.text = text
    }
}

/// Splits long Conversations, Emails, and Voice Memos into topic-sized text slices (`<= 900` chars, fitting inside
/// `EmbeddingGemma 2`'s 256-token `pack_256` lane without multi-topic vector dilution).
public enum SemanticDocumentChunker {
    public static let defaultPauseSeconds: Int64 = 3 * 3_600
    public static let defaultMaxChunkChars = 900
    public static let defaultMaxEmailChars = 3_600
    public static let defaultMaxTranscriptChars = 32_000

    private struct TimedSlice {
        let start: Int64
        let end: Int64
        let parts: [String]
    }

    /// Groups chronological Conversation Messages into dated session slices separated by `pauseSeconds` (default 3h)
    /// or `maxChunkChars` (default 900 characters).
    public static func chunkConversation(
        sourceID: String,
        title: String?,
        messages: [SemanticMessageLine],
        pauseSeconds: Int64 = defaultPauseSeconds,
        maxChunkChars: Int = defaultMaxChunkChars
    ) -> [SemanticSourceDocument] {
        let cap = max(64, maxChunkChars)
        let ordered = messages.enumerated()
            .filter { !$0.element.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { ($0.element.timestamp, $0.offset) < ($1.element.timestamp, $1.offset) }
            .map(\.element)
        guard !ordered.isEmpty else { return [] }

        var rawSlices: [TimedSlice] = []
        var currentLines: [String] = []
        var currentChars = 0
        var sliceStart = ordered[0].timestamp
        var previousStamp = ordered[0].timestamp

        for entry in ordered {
            let prefix = entry.speaker.isEmpty ? "" : "\(entry.speaker): "
            for part in splitLongText(prefix + entry.text, maxChars: cap) {
                let gapExceeded = !currentLines.isEmpty && (entry.timestamp - previousStamp) > pauseSeconds
                let sizeExceeded = !currentLines.isEmpty && (currentChars + 1 + part.count) > cap
                if gapExceeded || sizeExceeded {
                    rawSlices.append(TimedSlice(start: sliceStart, end: previousStamp, parts: currentLines))
                    currentLines = []
                    currentChars = 0
                    sliceStart = entry.timestamp
                }
                if currentLines.isEmpty { sliceStart = entry.timestamp }
                currentLines.append(part)
                currentChars += (currentChars == 0 ? 0 : 1) + part.count
                previousStamp = max(previousStamp, entry.timestamp)
            }
        }
        if !currentLines.isEmpty {
            rawSlices.append(TimedSlice(start: sliceStart, end: previousStamp, parts: currentLines))
        }

        var ordinalByStart: [Int64: Int] = [:]
        return rawSlices.map { slice in
            let seen = ordinalByStart[slice.start, default: 0]
            ordinalByStart[slice.start] = seen + 1
            let chunkID = seen == 0 ? "s-\(slice.start)" : "s-\(slice.start)-\(seen)"
            return SemanticSourceDocument(
                domain: .messages,
                sourceID: sourceID,
                chunkID: chunkID,
                spanStart: slice.start,
                spanEnd: max(slice.start, slice.end),
                updatedAt: max(slice.start, slice.end),
                title: title,
                text: slice.parts.joined(separator: "\n")
            )
        }
    }

    /// Slices a whole-record text body (such as an Email or plain Voice Memo transcript) into `maxChunkChars` parts.
    /// Slice 0 uses `chunkID = ""` so single-slice records and media-paired items keep their canonical base `itemKey`.
    public static func chunkTextRecord(
        domain: SearchDomainKind,
        accountScope: String = "default",
        sourceID: String,
        updatedAt: Int64,
        title: String?,
        headerPrefix: String? = nil,
        body: String,
        maxChunkChars: Int = defaultMaxChunkChars,
        maxTotalChars: Int = defaultMaxEmailChars,
        textComplete: Bool = true
    ) -> [SemanticSourceDocument] {
        let cap = max(64, maxChunkChars)
        let prefix = headerPrefix?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedBody = String(body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(max(cap, maxTotalChars)))
        if trimmedBody.isEmpty {
            let fallback = prefix.isEmpty ? (title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") : prefix
            guard !fallback.isEmpty else { return [] }
            return [
                SemanticSourceDocument(
                    domain: domain, accountScope: accountScope, sourceID: sourceID, updatedAt: updatedAt,
                    title: title, text: String(fallback.prefix(cap)), textComplete: textComplete
                )
            ]
        }
        let boundedPrefix: String
        let bodyBudget: Int
        if prefix.isEmpty {
            boundedPrefix = ""
            bodyBudget = cap
        } else {
            let maxPrefix = max(0, cap - 65)
            boundedPrefix = maxPrefix > 0 ? String(prefix.prefix(maxPrefix)) : ""
            bodyBudget = boundedPrefix.isEmpty ? cap : max(64, cap - boundedPrefix.count - 1)
        }
        let parts = packSentences(trimmedBody, maxChars: bodyBudget)
        return parts.enumerated().map { index, part in
            let combined = boundedPrefix.isEmpty ? part : "\(boundedPrefix)\n\(part)"
            return SemanticSourceDocument(
                domain: domain,
                accountScope: accountScope,
                sourceID: sourceID,
                chunkID: index == 0 ? "" : String(index),
                updatedAt: updatedAt,
                title: title,
                text: combined,
                textComplete: textComplete
            )
        }
    }

    /// Slices timed Voice Memo transcript segments into `maxChunkChars` windows preserving `[spanStart, spanEnd]`.
    public static func chunkTimedSegments(
        domain: SearchDomainKind = .memos,
        sourceID: String,
        updatedAt: Int64,
        title: String?,
        baseEpoch: Int64,
        segments: [SemanticTimedSegment],
        maxChunkChars: Int = defaultMaxChunkChars
    ) -> [SemanticSourceDocument] {
        let cap = max(64, maxChunkChars)
        let nonEmpty = segments.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !nonEmpty.isEmpty else {
            return chunkTextRecord(
                domain: domain, sourceID: sourceID, updatedAt: updatedAt, title: title, body: "", maxChunkChars: cap
            )
        }
        var groups: [TimedSlice] = []
        var texts: [String] = []
        var chars = 0
        var winStart = baseEpoch + max(0, nonEmpty[0].startOffset)
        var winEnd = baseEpoch + max(0, nonEmpty[0].endOffset)

        for segment in nonEmpty {
            let segStart = baseEpoch + max(0, segment.startOffset)
            let segEnd = max(segStart, baseEpoch + max(0, segment.endOffset))
            for part in splitLongText(segment.text, maxChars: cap) {
                if !texts.isEmpty, chars + 1 + part.count > cap {
                    groups.append(TimedSlice(start: winStart, end: winEnd, parts: texts))
                    texts = []
                    chars = 0
                    winStart = segStart
                }
                if texts.isEmpty { winStart = segStart }
                texts.append(part)
                chars += (chars == 0 ? 0 : 1) + part.count
                winEnd = max(winEnd, segEnd)
            }
        }
        if !texts.isEmpty { groups.append(TimedSlice(start: winStart, end: winEnd, parts: texts)) }
        return groups.enumerated().map { index, group in
            SemanticSourceDocument(
                domain: domain,
                sourceID: sourceID,
                chunkID: index == 0 ? "" : String(index),
                spanStart: group.start,
                spanEnd: group.end,
                updatedAt: updatedAt,
                title: title,
                text: group.parts.joined(separator: " ")
            )
        }
    }

    /// Packs whole `NLTokenizer` sentences into parts of at most `maxChars`, so a slice never ends mid-sentence.
    /// A sentence longer than `maxChars`, or text the tokenizer finds no sentence in, falls back to
    /// `splitLongText`'s character windows.
    static func packSentences(_ text: String, maxChars: Int) -> [String] {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > maxChars else { return cleaned.isEmpty ? [] : [cleaned] }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = cleaned
        var sentences: [String] = []
        tokenizer.enumerateTokens(in: cleaned.startIndex..<cleaned.endIndex) { range, _ in
            let sentence = cleaned[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { sentences.append(sentence) }
            return true
        }
        guard !sentences.isEmpty else { return splitLongText(cleaned, maxChars: maxChars) }
        var parts: [String] = []
        var current = ""
        for piece in sentences.flatMap({ $0.count > maxChars ? splitLongText($0, maxChars: maxChars) : [$0] }) {
            if current.isEmpty {
                current = piece
            } else if current.count + 1 + piece.count <= maxChars {
                current += " " + piece
            } else {
                parts.append(current)
                current = piece
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    static func splitLongText(_ text: String, maxChars: Int) -> [String] {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        guard cleaned.count > maxChars else { return [cleaned] }
        var pieces: [String] = []
        var remaining = cleaned[...]
        while !remaining.isEmpty {
            if remaining.count <= maxChars {
                pieces.append(String(remaining))
                break
            }
            let prefixEnd = remaining.index(remaining.startIndex, offsetBy: maxChars)
            let window = remaining[..<prefixEnd]
            let splitPoint = window.lastIndex(of: "\n") ?? window.lastIndex(of: " ")
            if let splitPoint, remaining.distance(from: remaining.startIndex, to: splitPoint) >= maxChars / 3 {
                let piece = remaining[..<splitPoint].trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { pieces.append(piece) }
                remaining = remaining[remaining.index(after: splitPoint)...]
                    .drop { $0.isWhitespace || $0.isNewline }
            } else {
                pieces.append(String(window))
                remaining = remaining[prefixEnd...]
            }
        }
        return pieces
    }
}
