import Foundation
import SmithCore
import SmithVision

/// Domain-specific line-1 outcome extras for `cobble notes search`.
public struct NotesSearchOutcomeExtras: SmithDomainOutcomeExtras, Codable {
    public let stoppedEarly: Bool?
    public let scannedCount: Int?
    public let unreadableCount: Int?

    public init(stoppedEarly: Bool = false, scannedCount: Int? = nil, unreadableCount: Int? = nil) {
        self.stoppedEarly = stoppedEarly ? true : nil
        self.scannedCount = scannedCount
        self.unreadableCount = (unreadableCount ?? 0) > 0 ? unreadableCount : nil
    }
}

/// Permitted **Notes Account** summary emitted by `cobble notes accounts`.
public struct NotesAccountItem: Codable, Sendable, Equatable {
    public let account: String
    public let accountId: String
    public let accountName: String
    public let accountType: String
    public let noteCount: Int
    public let folderCount: Int

    public init(
        account: String,
        accountId: String,
        accountName: String,
        accountType: String,
        noteCount: Int,
        folderCount: Int
    ) {
        self.account = account
        self.accountId = accountId
        self.accountName = accountName
        self.accountType = accountType
        self.noteCount = noteCount
        self.folderCount = folderCount
    }
}

/// **Notes Folder** or **Smart Folder** summary emitted by `cobble notes folders`.
public struct NotesFolderItem: Codable, Sendable, Equatable {
    public let id: String
    public let account: String
    public let name: String
    public let path: String
    public let parentId: String?
    public let kind: String
    public let noteCount: Int

    public init(
        id: String,
        account: String,
        name: String,
        path: String,
        parentId: String? = nil,
        kind: String,
        noteCount: Int
    ) {
        self.id = id
        self.account = account
        self.name = name
        self.path = path
        self.parentId = parentId
        self.kind = kind
        self.noteCount = noteCount
    }
}

/// Interactive **Checklist Item** decoded from `NoteStoreProto`.
public struct NotesChecklistItem: Codable, Sendable, Equatable {
    public let id: String
    public let text: String
    public let checked: Bool
    public let indent: Int?

    public init(id: String, text: String, checked: Bool, indent: Int = 0) {
        self.id = id
        self.text = text
        self.checked = checked
        self.indent = indent > 0 ? indent : nil
    }
}

/// Decoded CRDT `ICTable` grid emitted on `cobble notes get --view full`.
public struct NotesTableItem: Codable, Sendable, Equatable {
    public let attachmentId: String
    public let rows: [[String]]
    public let rowCount: Int
    public let columnCount: Int

    public init(attachmentId: String, rows: [[String]]) {
        self.attachmentId = attachmentId
        self.rows = rows
        self.rowCount = rows.count
        self.columnCount = rows.first?.count ?? 0
    }
}

/// Inline hyperlink, rich card link, or note-to-note **Note Link** resolved to `found`, `missing`, or `unknown`.
public struct NotesLinkItem: Codable, Sendable, Equatable {
    public let kind: String
    public let url: String
    public let text: String?
    public let targetNoteId: String?
    public let status: String

    public init(
        kind: String,
        url: String,
        text: String? = nil,
        targetNoteId: String? = nil,
        status: String
    ) {
        self.kind = kind
        self.url = url
        self.text = text
        self.targetNoteId = targetNoteId
        self.status = status
    }
}

/// Word or phrase segment inside an audio **Embedded Transcript**.
public struct NotesEmbeddedTranscriptSegment: Codable, Sendable, Equatable {
    public let text: String
    public let start: Double?
    public let duration: Double?
    public let speaker: String?

    public init(text: String, start: Double? = nil, duration: Double? = nil, speaker: String? = nil) {
        self.text = text
        self.start = start
        self.duration = duration
        self.speaker = speaker
    }
}

/// Audio recording **Embedded Transcript** decoded from `ICTTAudioRecording` mergeable data.
public struct NotesEmbeddedTranscript: Codable, Sendable, Equatable {
    public let attachmentId: String
    public let source: String
    public let text: String
    public let summary: String?
    public let truncated: Bool?
    public let segments: [NotesEmbeddedTranscriptSegment]

    public init(
        attachmentId: String,
        source: String = "apple_notes",
        text: String,
        summary: String? = nil,
        truncated: Bool = false,
        segments: [NotesEmbeddedTranscriptSegment] = []
    ) {
        self.attachmentId = attachmentId
        self.source = source
        self.text = text
        self.summary = summary
        self.truncated = truncated ? true : nil
        self.segments = segments
    }
}

/// Attachment summary embedded inside `cobble notes get --view full`.
public struct NotesAttachmentSummary: Codable, Sendable, Equatable {
    public let id: String
    public let typeUti: String
    public let title: String?
    public let filename: String?
    public let localAvailable: Bool
    public let byteSize: Int64?
    public let ocrSummary: String?
    public let handwritingText: String?

    public init(
        id: String,
        typeUti: String,
        title: String? = nil,
        filename: String? = nil,
        localAvailable: Bool,
        byteSize: Int64? = nil,
        ocrSummary: String? = nil,
        handwritingText: String? = nil
    ) {
        self.id = id
        self.typeUti = typeUti
        self.title = title
        self.filename = filename
        self.localAvailable = localAvailable
        self.byteSize = byteSize
        self.ocrSummary = ocrSummary
        self.handwritingText = handwritingText
    }
}

/// Detailed attachment inspection record emitted by `cobble notes attachments inspect`.
public struct NotesAttachmentInspectItem: Codable, Sendable, Equatable {
    public let id: String
    public let noteId: String
    public let account: String
    public let typeUti: String
    public let title: String?
    public let filename: String?
    public let localAvailable: Bool
    public let byteSize: Int64?
    public let ocrSummary: String?
    public let handwritingText: String?
    public let extractedDocument: SmithRecognizedDocument?

    public init(
        id: String,
        noteId: String,
        account: String,
        typeUti: String,
        title: String? = nil,
        filename: String? = nil,
        localAvailable: Bool,
        byteSize: Int64? = nil,
        ocrSummary: String? = nil,
        handwritingText: String? = nil,
        extractedDocument: SmithRecognizedDocument? = nil
    ) {
        self.id = id
        self.noteId = noteId
        self.account = account
        self.typeUti = typeUti
        self.title = title
        self.filename = filename
        self.localAvailable = localAvailable
        self.byteSize = byteSize
        self.ocrSummary = ocrSummary
        self.handwritingText = handwritingText
        self.extractedDocument = extractedDocument
    }
}

/// Export receipt emitted by `cobble notes attachments export`.
public struct NotesAttachmentExportItem: Codable, Sendable, Equatable {
    public let id: String
    public let noteId: String
    public let account: String
    public let typeUti: String
    public let path: String
    public let bytesWritten: Int64

    public init(id: String, noteId: String, account: String, typeUti: String, path: String, bytesWritten: Int64) {
        self.id = id
        self.noteId = noteId
        self.account = account
        self.typeUti = typeUti
        self.path = path
        self.bytesWritten = bytesWritten
    }
}

/// Active body-verified **Note Tag** summary emitted by `cobble notes tags`.
public struct NotesTagItem: Codable, Sendable, Equatable {
    public let tag: String
    public let noteCount: Int
    public let accounts: [String]

    public init(tag: String, noteCount: Int, accounts: [String]) {
        self.tag = tag
        self.noteCount = noteCount
        self.accounts = accounts
    }
}
