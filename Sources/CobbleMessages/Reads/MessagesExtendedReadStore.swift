import Foundation
import SmithCore

/// Structured indexed filter passed to `MessagesExtendedReadStore.indexedMessageGuids`.
public struct IndexedSearchFilter: Sendable, Equatable {
    public let conversationGuid: String?
    public let senderHandles: Set<String>?
    public let fromMe: Bool?
    public let since: Date?
    public let before: Date?
    public let mediaOnly: Bool

    var hasMetadata: Bool {
        conversationGuid != nil || senderHandles != nil || fromMe != nil || since != nil || before != nil || mediaOnly
    }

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
    func indexedConversationGuids(matching filter: IndexedSearchFilter) throws -> Set<String>?
    func indexedMessageGuids(matching filter: IndexedSearchFilter) throws -> [String]?
}

public extension MessagesExtendedReadStore {
    func indexedConversationGuids(matching filter: IndexedSearchFilter) throws -> Set<String>? { nil }
}
