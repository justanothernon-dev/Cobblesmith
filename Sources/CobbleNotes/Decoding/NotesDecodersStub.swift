import Foundation
import SmithCore

/// Bounded `zlib` gzip decompression helper enforcing a `64 MiB` ceiling on decompressed bytes.
public enum NotesGzip {
    public static let defaultMaxDecompressedBytes = 64 * 1_024 * 1_024

    public static func gunzip(
        _ data: Data,
        maxDecompressedBytes: Int = defaultMaxDecompressedBytes
    ) throws -> Data {
        throw SmithError(code: "not_implemented", message: "NotesGzip.gunzip stub.")
    }
}

/// Decoded CRDT `ICTable` grid and column direction.
public struct NotesDecodedTable: Sendable, Equatable {
    public let rows: [[String]]
    public let isRightToLeft: Bool

    public init(rows: [[String]], isRightToLeft: Bool) {
        self.rows = rows
        self.isRightToLeft = isRightToLeft
    }
}

/// CRDT `ICTable` mergeable-data decoder (`maximumDepth = 4`, cycle protection, deleted-row filtering).
public enum NotesTableDecoder {
    public static let defaultMaxDepth = 4

    public static func decode(
        gzippedData: Data,
        nestedTablesByAttachmentId: [String: Data] = [:],
        maxDepth: Int = defaultMaxDepth
    ) throws -> NotesDecodedTable {
        throw SmithError(code: "not_implemented", message: "NotesTableDecoder.decode stub.")
    }
}

/// Decoded `ICTTAudioRecording` word-segment transcript builder.
public enum NotesAudioTranscriptDecoder {
    public static let defaultMaxSegments = 2_000

    public static func decode(
        mergeableData: Data,
        attachmentId: String,
        maxSegments: Int = defaultMaxSegments
    ) throws -> NotesEmbeddedTranscript {
        throw SmithError(code: "not_implemented", message: "NotesAudioTranscriptDecoder.decode stub.")
    }
}

/// Rendered Markdown, plain text, checklists, inline hashtag tokens, and attachment markers from `NoteStoreProto`.
public struct NotesRenderedBody: Sendable, Equatable {
    public let markdown: String
    public let plainText: String
    public let checklists: [NotesChecklistItem]
    public let inlineHashtags: [String]
    public let inlineLinks: [(url: String, text: String)]
    public let attachmentIdsInBody: [String]

    public init(
        markdown: String,
        plainText: String,
        checklists: [NotesChecklistItem] = [],
        inlineHashtags: [String] = [],
        inlineLinks: [(url: String, text: String)] = [],
        attachmentIdsInBody: [String] = []
    ) {
        self.markdown = markdown
        self.plainText = plainText
        self.checklists = checklists
        self.inlineHashtags = inlineHashtags
        self.inlineLinks = inlineLinks
        self.attachmentIdsInBody = attachmentIdsInBody
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.markdown == rhs.markdown
            && lhs.plainText == rhs.plainText
            && lhs.checklists == rhs.checklists
            && lhs.inlineHashtags == rhs.inlineHashtags
            && lhs.attachmentIdsInBody == rhs.attachmentIdsInBody
            && lhs.inlineLinks.count == rhs.inlineLinks.count
            && zip(lhs.inlineLinks, rhs.inlineLinks).allSatisfy { $0.url == $1.url && $0.text == $1.text }
    }
}

/// Renders `ZICNOTEDATA.ZDATA` gzipped `NoteStoreProto` blobs into Markdown, plain text, and structured runs.
public enum NotesMarkdownRenderer {
    public static func render(
        gzippedNoteData: Data,
        tablesByAttachmentId: [String: [[String]]] = [:],
        inlineHashtagsByAttachmentId: [String: String] = [:],
        inlineLinksByAttachmentId: [String: (url: String, text: String)] = [:]
    ) throws -> NotesRenderedBody {
        throw SmithError(code: "not_implemented", message: "NotesMarkdownRenderer.render stub.")
    }
}
