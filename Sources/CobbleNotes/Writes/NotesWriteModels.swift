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
