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
    /// `true` when the file is a preview Notes rendered rather than the original; absent otherwise.
    public var preview: Bool?

    public init(
        id: String, noteId: String, account: String, typeUti: String, path: String, bytesWritten: Int64,
        preview: Bool? = nil
    ) {
        self.id = id
        self.noteId = noteId
        self.account = account
        self.typeUti = typeUti
        self.path = path
        self.bytesWritten = bytesWritten
        self.preview = preview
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

// MARK: - Internal snapshot rows

/// One `ICNote` metadata row. Holds SQL-resident columns only, never `ZDATA`.
struct NotesNoteRow {
    let primaryKey: Int64
    let identifier: String
    let accountKey: Int64?
    let folderKey: Int64?
    let title: String
    let snippet: String?
    let created: Double?
    let modified: Double
    let isDeleted: Bool
    let isPlaceholder: Bool
    let isLocked: Bool
    let isPinned: Bool
    let isShared: Bool
    let hasLegacyHTML: Bool
    let hasChecklist: Bool
    let noteOpt: Int64
    let dataOpt: Int64?
    let attachmentOpt: Int64
    let attachmentCount: Int64
    let tableCount: Int64
    let matchesText: Bool

    init?(_ row: NotesSQLRow) {
        guard let key = row.int64("pk"), let identifier = row.string("identifier") else { return nil }
        primaryKey = key
        self.identifier = identifier
        accountKey = row.int64("account")
        folderKey = row.int64("folder")
        title = row.string("title") ?? ""
        snippet = row.string("snippet")
        created = row.double("created")
        modified = row.double("modified") ?? 0
        isDeleted = row.bool("deleted")
        isPlaceholder = row.bool("placeholder")
        isLocked = row.bool("locked")
        isPinned = row.bool("pinned")
        isShared = row.bool("shared")
        hasLegacyHTML = row.bool("legacy")
        hasChecklist = row.bool("checklist")
        noteOpt = row.int64("opt") ?? 0
        dataOpt = row.int64("dataOpt")
        attachmentOpt = row.int64("attachmentOpt") ?? 0
        attachmentCount = row.int64("attachmentCount") ?? 0
        tableCount = row.int64("tableCount") ?? 0
        matchesText = row.bool("matchesText")
    }

    /// Changes whenever the note row, its body row, any attachment row, or the modification time changes.
    var revision: String {
        let bits = String(modified.bitPattern, radix: 16)
        let padded = String(repeating: "0", count: max(0, 16 - bits.count)) + bits
        return "\(noteOpt):\(dataOpt ?? 0):\(attachmentOpt):0x\(padded)"
    }

    var cursor: NotesCursor {
        NotesCursor(modifiedBits: modified.bitPattern, primaryKey: primaryKey)
    }
}

/// One `ICFolder` row with its `/`-separated path inside its account.
struct NotesFolderRecord {
    let primaryKey: Int64
    let identifier: String
    let name: String
    let accountKey: Int64?
    let parentKey: Int64?
    let type: Int64
    let revision: String
    let isDeleted: Bool
    let hasSmartQuery: Bool
    let isShared: Bool
    var path = ""

    var isTrash: Bool { type == 1 }

    var kind: String {
        if type == 2 || hasSmartQuery { return "smart" }
        if isTrash || identifier.hasPrefix("DefaultFolder") || identifier.hasPrefix("TrashFolder") { return "system" }
        return "folder"
    }
}

/// One `ICAttachment` row joined to its `ICMedia` row.
struct NotesAttachmentRow {
    static let tableUTI = "com.apple.notes.table"

    let identifier: String
    let typeUTI: String
    let title: String?
    let urlString: String?
    let ocrSummary: String?
    let handwritingSummary: String?
    let mergeableData: Data?
    let mediaIdentifier: String?
    let filename: String?
    let generation: String?

    init?(_ row: NotesSQLRow) {
        guard let identifier = row.string("identifier") else { return nil }
        self.identifier = identifier
        typeUTI = row.string("uti") ?? ""
        title = row.string("title")
        urlString = row.string("url")
        ocrSummary = row.string("ocr")
        handwritingSummary = row.string("handwriting")
        mergeableData = row.data("mergeable")
        mediaIdentifier = row.string("mediaIdentifier")
        filename = row.string("filename")
        generation = row.string("generation")
    }

    var isTable: Bool { typeUTI == Self.tableUTI }
    var isAudio: Bool { typeUTI.contains("audio") || typeUTI == "public.mp3" }
}
