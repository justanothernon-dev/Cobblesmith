import Foundation
import SmithCore
import SmithIdentity

extension MessagesReadService {
    public func search(
        _ options: MessagesSearchOptions
    ) async throws -> MessagesReadOutput<SearchHitItem> {
        guard !options.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Self.usageError("The search query must contain text.")
        }
        let limit = try Self.positive(options.limit ?? 10, flag: "--limit")
        let window = try MessageReadWindow(
            since: options.since, before: options.before, cursor: options.cursor, now: now()
        )
        let target = try await resolveOptionalTarget(options.inTarget)
        let sender = try resolveSender(options.from, target: target)
        let filter = IndexedSearchFilter(
            conversationGuid: target?.conversation.id, senderHandles: sender.handles, fromMe: sender.fromMe,
            since: window.since, before: window.before, mediaOnly: options.mediaOnly
        )
        let selection = SearchSelection(
            query: options.query, window: window, sender: sender, mediaOnly: options.mediaOnly
        )
        let matches: (hits: [Hit], warnings: [String])
        if let fast = try await engine.fastSearch(FastSearchRequest(
                selection: selection, target: target?.conversation, filter: filter, limit: limit
        )) {
            matches = (fast.hits.map { Hit(conversation: $0.conversation, message: $0.message) }, fast.warnings)
        } else {
            let indexed = try indexedCandidates(filter)
            matches = try await searchMessages(selection, target: target?.conversation, indexed: indexed)
        }
        let hits = Array(matches.hits.prefix(limit))
        let next = matches.hits.count > limit ? hits.last.map { MessagesCursor(message: $0.message).token } : nil
        var attachmentWarnings: [String] = []
        let rendered = try renderHits(hits, attachmentWarnings: &attachmentWarnings)
        let targetWarnings = target?.conversation.loadError.map { [$0.message] } ?? []
        let warnings = targetWarnings + matches.warnings + attachmentWarnings
        return output(
            rendered,
            meta: SmithMeta(
                command: "messages search", contactsAccess: contactResolver.authorizationStatus().rawValue,
                partial: !warnings.isEmpty, partialFailure: !warnings.isEmpty,
                warnings: warnings, nextCursor: next, query: options.query
            )
        )
    }

    private struct Hit {
        let conversation: EngineConversationSnapshot
        let message: EngineMessageSnapshot
    }

    private struct IndexedCandidates {
        let messageIDs: Set<String>
        var conversationIDs: Set<String>?
    }

    private func indexedCandidates(_ filter: IndexedSearchFilter) throws -> IndexedCandidates? {
        guard let ids = try indexStore?.indexedMessageGuids(matching: filter) else { return nil }
        let chats = ids.isEmpty || filter.conversationGuid != nil
            ? nil
            : try indexStore?.indexedConversationGuids(matching: filter)
        return IndexedCandidates(messageIDs: Set(ids), conversationIDs: chats)
    }

    private func searchMessages(
        _ selection: SearchSelection, target: EngineConversationSnapshot?, indexed: IndexedCandidates?
    ) async throws -> (hits: [Hit], warnings: [String]) {
        guard indexed?.messageIDs.isEmpty != true else { return ([], []) }
        var warnings: [String] = []
        let conversations: [EngineConversationSnapshot]
        if let target {
            conversations = [target]
        } else if let ids = indexed?.conversationIDs {
            conversations = try await engine.listConversations(matchingIDs: ids)
            warnings = ids.subtracting(conversations.map(\.id)).sorted().map {
                "Conversation \($0) could not be loaded."
            }
        } else {
            conversations = try await engine.listConversations()
        }
        var hits: [Hit] = []
        for conversation in conversations {
            let loaded = await load(conversation)
            let eligible = loaded.messages.filter {
                (indexed?.messageIDs.contains(engine.storageGuid(for: $0)) ?? true) && selection.includes($0)
            }
            warnings += Self.readWarnings(loaded, messages: eligible)
            hits += eligible.compactMap { message in
                guard message.decodeError == nil,
                      message.text?.range(of: selection.query, options: .caseInsensitive) != nil
                else { return nil }
                return Hit(conversation: conversation, message: message)
            }
        }
        hits.sort { MessagesCursor(message: $0.message).precedes(MessagesCursor(message: $1.message)) }
        // A SQLite message can be linked to more than one chat.
        var seen = Set<String>()
        return (hits.filter { seen.insert($0.message.id).inserted }, warnings)
    }

    private func renderHits(_ hits: [Hit], attachmentWarnings: inout [String]) throws -> [SearchHitItem] {
        let renderer = MessagesReadRendering(engine: engine)
        let participants = hits.map { renderer.participants($0.conversation, messages: [$0.message]) }
        let names = try participantNames(participants.flatMap { $0 })
        var items: [SearchHitItem] = []
        for (hit, recipients) in zip(hits, participants) {
            let renderedMessage = renderer.makeMessage(
                hit.message, includeSender: true, attachmentWarnings: &attachmentWarnings
            )
            items.append(SearchHitItem(
                conversationId: hit.conversation.id, conversationTitle: hit.conversation.title,
                participants: recipients.map { $0.named(names[$0.handle]) },
                message: renderedMessage
            ))
        }
        return items
    }
}
