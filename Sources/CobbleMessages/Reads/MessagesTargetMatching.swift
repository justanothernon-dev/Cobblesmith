import Foundation
import SmithCore
import SmithIdentity

/// The one owner of group-title targets, shared by read and write target resolution.
enum MessagesTargetMatching {
    /// Compares titles the way people type them: surrounding whitespace and letter case never matter.
    static func titleKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .caseInsensitive, locale: nil)
    }

    static func titleEquals(_ title: String?, _ query: String) -> Bool {
        guard let title = MessagesReadRendering.nonEmptyTitle(title) else { return false }
        let key = titleKey(query)
        return !key.isEmpty && titleKey(title) == key
    }

    /// Only a group Conversation's real title is a target; one-to-one display names never are.
    static func isTitledGroup(_ conversation: EngineConversationSnapshot, _ query: String) -> Bool {
        conversation.type == "group" && conversation.loadError == nil && titleEquals(conversation.title, query)
    }

    /// The lone group whose title equals `raw`, or `nil` when no group title matches. A title that
    /// matches another title or any Contact Card of that name exits `10` rather than guessing, and
    /// a degraded Contacts grant fails closed because that clash cannot be checked. Title matches are
    /// counted before loading, so a group that fails to load can never narrow the choice to one.
    static func resolveTitle(
        _ raw: String,
        engine: any MessagesReadEngine,
        contactResolver: ContactResolver
    ) async throws -> EngineConversationSnapshot? {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !isConversationID(query), !HandleKeys.looksLikeHandle(query) else { return nil }
        let ids = try await engine.conversationIDs(matchingTitle: query)
        guard !ids.isEmpty else { return nil }
        let snapshots = try await engine.listConversations(matchingIDs: ids)
        let loaded = Dictionary(snapshots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var titled: [EngineConversationSnapshot] = []
        var unloaded: [String] = []
        for id in ids.sorted() {
            guard let snapshot = loaded[id], snapshot.loadError == nil else { unloaded.append(id); continue }
            if isTitledGroup(snapshot, query) { titled.append(snapshot) }
        }
        guard !titled.isEmpty || !unloaded.isEmpty else { return nil }
        let cards = try contactResolver.searchByName(query)
        if titled.count == 1 && unloaded.isEmpty && cards.isEmpty { return titled[0] }
        if titled.isEmpty && unloaded.count == 1 && cards.isEmpty {
            throw SmithError(
                code: "messages_load_failed", message: "The Conversation with that title could not be read.",
                exitCode: .runtimeOrUncertainFailure, retrySafe: true, hint: "Retry, or use its Conversation ID."
            )
        }
        var candidates = titled.map {
            SmithCandidate(
                id: $0.id,
                displayName: MessagesReadRendering.nonEmptyTitle($0.title) ?? $0.id,
                handles: $0.participants.filter { !$0.isSelf }.map(\.handle)
            )
        }
        candidates += unloaded.map { SmithCandidate(id: $0, displayName: query, handles: []) }
        for card in cards {
            candidates.append(try await cardCandidate(card, engine: engine, contactResolver: contactResolver))
        }
        throw SmithError(
            code: "ambiguous_target",
            message: "The name matches a group title and another target.",
            exitCode: .ambiguousTarget,
            retrySafe: true,
            hint: "Choose one candidate by id. A Contact Card with no Conversation needs new --to.",
            candidates: candidates
        )
    }

    /// Only a `service;-|+;id` Conversation ID is excluded, so a title may itself contain `;`.
    static func isConversationID(_ query: String) -> Bool {
        query.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false).count == 3
    }

    static func singleConversations(
        _ chats: [EngineConversationSnapshot], handles: Set<String>, normalize: (String) -> String
    ) -> [EngineConversationSnapshot] {
        let keys = Set(handles.map(normalize))
        return chats.filter { chat in
            let peers = Set(chat.participants.filter { !$0.isSelf }.map { normalize($0.handle) })
            guard chat.type == "single", peers.count == 1, let peer = peers.first else { return false }
            return keys.contains(peer)
        }
    }

    /// A Contact Card candidate is retryable: its one-to-one Conversation id, else its first Handle.
    private static func cardCandidate(
        _ card: ContactCard,
        engine: any MessagesReadEngine,
        contactResolver: ContactResolver
    ) async throws -> SmithCandidate {
        let handles = (card.phoneHandles + card.emailHandles).map(contactResolver.normalizeHandle)
        let chats = handles.isEmpty ? [] : try await engine.conversations(matchingHandles: Set(handles))
        let matches = singleConversations(chats, handles: Set(handles), normalize: contactResolver.normalizeHandle)
        let oneToOne = matches.min { $0.id < $1.id }
        return SmithCandidate(
            id: oneToOne?.id ?? handles.first ?? card.id, displayName: card.displayName, handles: handles
        )
    }
}

extension SQLiteChatStore {
    /// IDs of Conversations whose `chat.display_name` equals `title` under the shared title rule.
    func conversationGuids(matchingTitle title: String) throws -> Set<String> {
        Set(try titledConversations().filter { MessagesTargetMatching.titleEquals($0.title, title) }.map(\.guid))
    }
}

// Both live engines answer title and card lookups with indexed queries, never by listing every Conversation.
extension LiveBeeperMessagesEngine {
    public func conversationIDs(matchingTitle title: String) async throws -> Set<String> {
        try chatStore.conversationGuids(matchingTitle: title)
    }

    public func conversations(matchingHandles handles: Set<String>) async throws -> [EngineConversationSnapshot] {
        let ids = Set(try chatStore.conversationGuids(
            matchingHandles: handles, normalize: contactResolver.normalizeHandle
        ))
        return ids.isEmpty ? [] : try await listConversations(matchingIDs: ids)
    }
}

extension LiveBeeperMessagesWriteEngine {
    public func conversationIDs(matchingTitle title: String) async throws -> Set<String> {
        try store.conversationGuids(matchingTitle: title)
    }
}
