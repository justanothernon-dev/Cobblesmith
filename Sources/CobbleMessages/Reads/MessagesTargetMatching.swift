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
    /// a degraded Contacts grant fails closed because that clash cannot be checked.
    static func resolveTitle(
        _ raw: String,
        engine: any MessagesReadEngine,
        contactResolver: ContactResolver
    ) async throws -> EngineConversationSnapshot? {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !query.contains(";"), !MessagesHandle.looksLikeHandle(query) else { return nil }
        let titled = try await engine.conversations(matchingTitle: query)
            .filter { isTitledGroup($0, query) }
            .sorted { $0.id < $1.id }
        guard !titled.isEmpty else { return nil }
        let cards = try contactResolver.searchByName(query)
        if titled.count == 1 && cards.isEmpty { return titled[0] }
        var candidates = titled.map {
            SmithCandidate(
                id: $0.id,
                displayName: MessagesReadRendering.nonEmptyTitle($0.title) ?? $0.id,
                handles: $0.participants.filter { !$0.isSelf }.map(\.handle)
            )
        }
        for card in cards {
            candidates.append(try await cardCandidate(card, engine: engine))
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

    /// A Contact Card candidate is retryable: its one-to-one Conversation id, else its first Handle.
    private static func cardCandidate(
        _ card: ContactCard,
        engine: any MessagesReadEngine
    ) async throws -> SmithCandidate {
        let handles = (card.phoneHandles + card.emailHandles).map(SQLiteChatStore.normalizedHandle)
        let keys = Set(handles.flatMap(MessagesHandle.keys))
        let chats = handles.isEmpty ? [] : try await engine.conversations(matchingHandles: Set(handles))
        let oneToOne = chats.filter { chat in
            let peers = chat.participants.filter { !$0.isSelf }
            guard chat.type == "single", peers.count == 1, let peer = peers.first else { return false }
            return !keys.isDisjoint(with: MessagesHandle.keys(peer.handle))
        }.min { $0.id < $1.id }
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

// Both live engines answer title targets with one indexed lookup, never by listing every Conversation.
extension LiveBeeperMessagesEngine {
    public func conversations(matchingTitle title: String) async throws -> [EngineConversationSnapshot] {
        let ids = try chatStore.conversationGuids(matchingTitle: title)
        return ids.isEmpty ? [] : try await listConversations(matchingIDs: ids)
    }
}

extension LiveBeeperMessagesWriteEngine {
    public func conversations(matchingTitle title: String) async throws -> [EngineConversationSnapshot] {
        let ids = try store.conversationGuids(matchingTitle: title)
        return ids.isEmpty ? [] : try await listConversations(matchingIDs: ids)
    }
}
