import Foundation
import SmithCore
import SmithIdentity

/// Options controlling `unread`, `recent`, and `owe` Conversation read queries.
public struct MessagesReadOptions: Sendable, Equatable {
    public let noGroups: Bool
    public let skipReactionOnly: Bool
    public let all: Bool
    public let includeAutomated: Bool
    public let noAutomated: Bool
    public let limit: Int?
    public let since: String?
    public let before: String?
    public let contextSince: String?
    public let cursor: String?
    public let view: OutputView

    public init(
        noGroups: Bool = false,
        skipReactionOnly: Bool = false,
        all: Bool = false,
        includeAutomated: Bool = false,
        noAutomated: Bool = false,
        limit: Int? = nil,
        since: String? = nil,
        before: String? = nil,
        contextSince: String? = nil,
        cursor: String? = nil,
        view: OutputView = .summary
    ) {
        self.noGroups = noGroups
        self.skipReactionOnly = skipReactionOnly
        self.all = all
        self.includeAutomated = includeAutomated
        self.noAutomated = noAutomated
        self.limit = limit
        self.since = since
        self.before = before
        self.contextSince = contextSince
        self.cursor = cursor
        self.view = view
    }
}

/// Passive Conversation, history, and indexed search reads.
public struct MessagesReadService: Sendable {
    static let unreadDefaultCount = 15
    static let unreadActiveWindow: TimeInterval = 5 * 86_400
    static let recentDefaultCount = 15
    static let oweDefaultCount = 10
    static let defaultTurnCount = 2

    let engine: any MessagesReadEngine
    let indexStore: (any MessagesExtendedReadStore)?
    let contactResolver: ContactResolver
    let now: @Sendable () -> Date

    public init(
        engine: any MessagesReadEngine,
        indexStore: (any MessagesExtendedReadStore)? = nil,
        contactResolver: ContactResolver = ContactResolver(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.engine = engine
        self.indexStore = indexStore
        self.contactResolver = contactResolver
        self.now = now
    }
}
