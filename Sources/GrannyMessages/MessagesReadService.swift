import Foundation
import GrannyCore

/// Options controlling `unread`, `recent`, and `owe` Conversation read queries.
public struct MessagesReadOptions: Sendable, Equatable {
    public let noGroups: Bool
    public let skipReactionOnly: Bool
    public let all: Bool
    public let includeAutomated: Bool
    public let limit: Int?
    public let since: String?
    public let before: String?
    public let contextSince: String?
    public let cursor: String?

    public init(
        noGroups: Bool = false,
        skipReactionOnly: Bool = false,
        all: Bool = false,
        includeAutomated: Bool = false,
        limit: Int? = nil,
        since: String? = nil,
        before: String? = nil,
        contextSince: String? = nil,
        cursor: String? = nil
    ) {
        self.noGroups = noGroups
        self.skipReactionOnly = skipReactionOnly
        self.all = all
        self.includeAutomated = includeAutomated
        self.limit = limit
        self.since = since
        self.before = before
        self.contextSince = contextSince
        self.cursor = cursor
    }
}

/// Deep Sendable facade for Wave 1 Messages conversation reads.
public struct MessagesReadService: Sendable {
    private let engine: any MessagesReadEngine
    private let contactResolver: ContactResolver
    private let now: @Sendable () -> Date

    public init(
        engine: any MessagesReadEngine,
        contactResolver: ContactResolver = ContactResolver(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.engine = engine
        self.contactResolver = contactResolver
        self.now = now
    }

    public func unread(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> MessagesReadOutput<ConversationReadItem> {
        _ = (options, engine, contactResolver, now)
        throw GrannyError(
            code: "not_implemented",
            message: "MessagesReadService.unread is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func recent(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> MessagesReadOutput<ConversationReadItem> {
        _ = (options, engine, contactResolver, now)
        throw GrannyError(
            code: "not_implemented",
            message: "MessagesReadService.recent is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func owe(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> MessagesReadOutput<ConversationReadItem> {
        _ = (options, engine, contactResolver, now)
        throw GrannyError(
            code: "not_implemented",
            message: "MessagesReadService.owe is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
