import Foundation
import SmithCore

/// **Note** summary and full-detail item emitted by `cobble notes list`, `search`, and `get`.
public struct NoteReadItem: Codable, Sendable, Equatable {
    public var id: String
    public var account: String
    public var folderId: String
    public var folderPath: String
    public var title: String
    public var snippet: String?
    public var createdAt: String
    public var modifiedAt: String
    public var revision: String
    public var pinned: Bool?
    public var locked: Bool?
    public var trashed: Bool?
    public var shared: Bool?
    public var legacyHtmlOnly: Bool?
    public var hasChecklist: Bool?
    public var hasTable: Bool?
    public var hasAttachments: Bool?
    public var coreDataId: String?
    public var markdown: String?
    public var plainText: String?
    public var checklists: [NotesChecklistItem]?
    public var tables: [NotesTableItem]?
    public var tags: [String]?
    public var links: [NotesLinkItem]?
    public var attachments: [NotesAttachmentSummary]?
    public var embeddedTranscripts: [NotesEmbeddedTranscript]?

    public init(
        id: String,
        account: String,
        folderId: String,
        folderPath: String,
        title: String,
        snippet: String? = nil,
        createdAt: String,
        modifiedAt: String,
        revision: String
    ) {
        self.id = id
        self.account = account
        self.folderId = folderId
        self.folderPath = folderPath
        self.title = title
        self.snippet = snippet
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.revision = revision
    }
}

/// Filter parameters for `cobble notes list`.
public struct NotesListQuery: Sendable, Equatable {
    public static let defaultLimit = 25
    public static let maxLimit = 200

    public var account: String?
    public var folder: String?
    public var pinnedOnly: Bool
    public var includeTrashed: Bool
    public var updatedAfter: Date?
    public var limit: Int
    public var cursor: String?
    public var view: OutputView

    public init(
        account: String? = nil,
        folder: String? = nil,
        pinnedOnly: Bool = false,
        includeTrashed: Bool = false,
        updatedAfter: Date? = nil,
        limit: Int = Self.defaultLimit,
        cursor: String? = nil,
        view: OutputView = .summary
    ) {
        self.account = account
        self.folder = folder
        self.pinnedOnly = pinnedOnly
        self.includeTrashed = includeTrashed
        self.updatedAfter = updatedAfter
        self.limit = limit
        self.cursor = cursor
        self.view = view
    }
}

/// Content feature filters supported by `cobble notes search --has`.
public enum NotesContentFeature: String, Codable, Sendable, Equatable, CaseIterable {
    case checklists
    case tables
    case attachments
    case drawings
    case audio
    case links
}

/// Filter and scan-budget parameters for `cobble notes search`.
public struct NotesSearchQuery: Sendable, Equatable {
    public static let defaultMetadataScanLimit = 2_000
    public static let defaultContentDecodeLimit = 500

    public var query: String?
    public var account: String?
    public var folder: String?
    public var tag: String?
    public var pinnedOnly: Bool
    public var unlockedOnly: Bool
    public var hasFeature: NotesContentFeature?
    public var updatedAfter: Date?
    public var limit: Int
    public var cursor: String?
    public var view: OutputView
    public var metadataScanLimit: Int
    public var contentDecodeLimit: Int

    public init(
        query: String? = nil,
        account: String? = nil,
        folder: String? = nil,
        tag: String? = nil,
        pinnedOnly: Bool = false,
        unlockedOnly: Bool = false,
        hasFeature: NotesContentFeature? = nil,
        updatedAfter: Date? = nil,
        limit: Int = NotesListQuery.defaultLimit,
        cursor: String? = nil,
        view: OutputView = .summary,
        metadataScanLimit: Int = Self.defaultMetadataScanLimit,
        contentDecodeLimit: Int = Self.defaultContentDecodeLimit
    ) {
        self.query = query
        self.account = account
        self.folder = folder
        self.tag = tag
        self.pinnedOnly = pinnedOnly
        self.unlockedOnly = unlockedOnly
        self.hasFeature = hasFeature
        self.updatedAfter = updatedAfter
        self.limit = limit
        self.cursor = cursor
        self.view = view
        self.metadataScanLimit = metadataScanLimit
        self.contentDecodeLimit = contentDecodeLimit
    }
}

/// Request payload for `cobble notes attachments export`.
public struct NotesAttachmentExportRequest: Sendable, Equatable {
    public var noteId: String
    public var attachmentId: String?
    public var outputFilePath: String?
    public var outputDirectoryPath: String?
    public var overwrite: Bool

    public init(
        noteId: String,
        attachmentId: String? = nil,
        outputFilePath: String? = nil,
        outputDirectoryPath: String? = nil,
        overwrite: Bool = false
    ) {
        self.noteId = noteId
        self.attachmentId = attachmentId
        self.outputFilePath = outputFilePath
        self.outputDirectoryPath = outputDirectoryPath
        self.overwrite = overwrite
    }
}
