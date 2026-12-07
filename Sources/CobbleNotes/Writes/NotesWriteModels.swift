import Foundation
import SmithCore

/// **Write Receipt** emitted by `cobble notes` basic `ScriptingBridge` and opt-in `Shortcuts` mutations.
public struct NotesWriteReceipt: Codable, Sendable, Equatable {
    public var id: String
    public var coreDataId: String?
    public var account: String
    public var folderId: String?
    public var folderPath: String?
    public var title: String?
    public var name: String?
    public var revision: String?
    public var action: String
    public var engine: String
    public var elapsedMs: Int?
    public var readbackAttempts: Int?
    public var trashed: Bool?

    public init(
        id: String,
        coreDataId: String? = nil,
        account: String,
        folderId: String? = nil,
        folderPath: String? = nil,
        title: String? = nil,
        name: String? = nil,
        revision: String? = nil,
        action: String,
        engine: String,
        elapsedMs: Int? = nil,
        readbackAttempts: Int? = nil,
        trashed: Bool = false
    ) {
        self.id = id
        self.coreDataId = coreDataId
        self.account = account
        self.folderId = folderId
        self.folderPath = folderPath
        self.title = title
        self.name = name
        self.revision = revision
        self.action = action
        self.engine = engine
        self.elapsedMs = elapsedMs
        self.readbackAttempts = readbackAttempts
        self.trashed = trashed ? true : nil
    }
}

/// Parameters for `cobble notes create`.
public struct NotesCreateRequest: Sendable, Equatable {
    public var title: String?
    public var body: String?
    public var htmlBody: String?
    public var markdown: Bool
    public var account: String?
    public var folder: String?
    public var dryRun: Bool

    public init(
        title: String? = nil,
        body: String? = nil,
        htmlBody: String? = nil,
        markdown: Bool = false,
        account: String? = nil,
        folder: String? = nil,
        dryRun: Bool = false
    ) {
        self.title = title
        self.body = body
        self.htmlBody = htmlBody
        self.markdown = markdown
        self.account = account
        self.folder = folder
        self.dryRun = dryRun
    }
}

/// Parameters for `cobble notes update <id>`.
public struct NotesUpdateRequest: Sendable, Equatable {
    public var id: String
    public var title: String?
    public var body: String?
    public var htmlBody: String?
    public var ifRevision: String?
    public var dryRun: Bool

    public init(
        id: String,
        title: String? = nil,
        body: String? = nil,
        htmlBody: String? = nil,
        ifRevision: String? = nil,
        dryRun: Bool = false
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.htmlBody = htmlBody
        self.ifRevision = ifRevision
        self.dryRun = dryRun
    }
}

/// Parameters for `cobble notes move <id>`.
public struct NotesMoveRequest: Sendable, Equatable {
    public var id: String
    public var folder: String
    public var account: String?
    public var ifRevision: String?
    public var dryRun: Bool

    public init(
        id: String,
        folder: String,
        account: String? = nil,
        ifRevision: String? = nil,
        dryRun: Bool = false
    ) {
        self.id = id
        self.folder = folder
        self.account = account
        self.ifRevision = ifRevision
        self.dryRun = dryRun
    }
}

/// Parameters for `cobble notes trash <id>`.
public struct NotesTrashRequest: Sendable, Equatable {
    public var id: String
    public var ifRevision: String?
    public var dryRun: Bool

    public init(id: String, ifRevision: String? = nil, dryRun: Bool = false) {
        self.id = id
        self.ifRevision = ifRevision
        self.dryRun = dryRun
    }
}

/// Parameters for `cobble notes folder create`.
public struct NotesFolderCreateRequest: Sendable, Equatable {
    public var name: String
    public var account: String?
    public var parent: String?
    public var dryRun: Bool

    public init(name: String, account: String? = nil, parent: String? = nil, dryRun: Bool = false) {
        self.name = name
        self.account = account
        self.parent = parent
        self.dryRun = dryRun
    }
}

/// Parameters for `cobble notes folder rename`.
public struct NotesFolderRenameRequest: Sendable, Equatable {
    public var folder: String
    public var name: String
    public var account: String?
    public var dryRun: Bool

    public init(folder: String, name: String, account: String? = nil, dryRun: Bool = false) {
        self.folder = folder
        self.name = name
        self.account = account
        self.dryRun = dryRun
    }
}

/// Parameters for `cobble notes folder trash`.
public struct NotesFolderTrashRequest: Sendable, Equatable {
    public var folder: String
    public var account: String?
    public var dryRun: Bool

    public init(folder: String, account: String? = nil, dryRun: Bool = false) {
        self.folder = folder
        self.account = account
        self.dryRun = dryRun
    }
}
