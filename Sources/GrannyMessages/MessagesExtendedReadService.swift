import Foundation
import GrannyCore

/// Structured indexed filter passed to `MessagesExtendedReadStore.indexedMessageGuids`.
public struct IndexedSearchFilter: Sendable, Equatable {
    public let conversationGuid: String?
    public let senderHandles: Set<String>?
    public let fromMe: Bool?
    public let since: Date?
    public let before: Date?
    public let mediaOnly: Bool

    public init(
        conversationGuid: String? = nil,
        senderHandles: Set<String>? = nil,
        fromMe: Bool? = nil,
        since: Date? = nil,
        before: Date? = nil,
        mediaOnly: Bool = false
    ) {
        self.conversationGuid = conversationGuid
        self.senderHandles = senderHandles
        self.fromMe = fromMe
        self.since = since
        self.before = before
        self.mediaOnly = mediaOnly
    }
}

/// Indexed read-only query seam backing full-history `who` and metadata-filtered `search`.
public protocol MessagesExtendedReadStore: Sendable {
    func conversationGuids(matchingHandles handles: Set<String>) throws -> [String]
    func indexedMessageGuids(matching filter: IndexedSearchFilter) throws -> [String]?
}

/// In-memory fixture implementation of `MessagesExtendedReadStore` for deterministic tests.
public final class FixtureMessagesExtendedReadStore: MessagesExtendedReadStore, @unchecked Sendable {
    private let lock = NSLock()
    private let handleToGuids: [String: [String]]
    private let indexedMessages: [EngineMessageSnapshot]

    public init(
        handleToGuids: [String: [String]] = [:],
        indexedMessages: [EngineMessageSnapshot] = []
    ) {
        self.handleToGuids = handleToGuids
        self.indexedMessages = indexedMessages
    }

    public func conversationGuids(matchingHandles handles: Set<String>) throws -> [String] {
        lock.withLock {
            var ordered: [String] = []
            var seen = Set<String>()
            for handle in handles.sorted() {
                for guid in handleToGuids[handle] ?? [] where seen.insert(guid).inserted {
                    ordered.append(guid)
                }
            }
            return ordered
        }
    }

    public func indexedMessageGuids(matching filter: IndexedSearchFilter) throws -> [String]? {
        lock.withLock {
            guard !indexedMessages.isEmpty else { return nil }
            return indexedMessages.filter { msg in
                if let conversationGuid = filter.conversationGuid, msg.threadId != conversationGuid { return false }
                if let fromMe = filter.fromMe, msg.isFromMe != fromMe { return false }
                if let senderHandles = filter.senderHandles, !senderHandles.contains(msg.senderHandle) { return false }
                if let since = filter.since, msg.timestamp < since { return false }
                if let before = filter.before, msg.timestamp > before { return false }
                if filter.mediaOnly && msg.attachments.isEmpty { return false }
                return true
            }.map(\.id)
        }
    }
}

/// Read-only `thread`, `search`, and full-history `who` service built above `MessagesReadEngine`.
public struct MessagesExtendedReadService: Sendable {
    private let engine: any MessagesReadEngine
    private let indexStore: (any MessagesExtendedReadStore)?
    private let contactResolver: ContactResolver
    private let now: @Sendable () -> Date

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

    public func thread(
        _ options: MessagesThreadOptions
    ) async throws -> MessagesReadOutput<ConversationReadItem> {
        _ = (options, engine, indexStore, contactResolver, now)
        throw GrannyError(
            code: "not_implemented",
            message: "MessagesExtendedReadService.thread is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func search(
        _ options: MessagesSearchOptions
    ) async throws -> MessagesReadOutput<SearchHitItem> {
        _ = (options, engine, indexStore, contactResolver, now)
        throw GrannyError(
            code: "not_implemented",
            message: "MessagesExtendedReadService.search is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func who(
        query: String
    ) async throws -> MessagesReadOutput<WhoConversationItem> {
        _ = (query, engine, indexStore, contactResolver, now)
        throw GrannyError(
            code: "not_implemented",
            message: "MessagesExtendedReadService.who is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}

extension SQLiteChatStore: MessagesExtendedReadStore {
    public func conversationGuids(matchingHandles handles: Set<String>) throws -> [String] {
        _ = handles
        throw GrannyError(
            code: "not_implemented",
            message: "SQLiteChatStore.conversationGuids is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func indexedMessageGuids(matching filter: IndexedSearchFilter) throws -> [String]? {
        _ = filter
        throw GrannyError(
            code: "not_implemented",
            message: "SQLiteChatStore.indexedMessageGuids is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
