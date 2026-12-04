import Foundation
import SmithCore
import SmithIdentity

extension MessagesReadService {
    public func who(query: String) async throws -> MessagesReadOutput<WhoConversationItem> {
        let handles = try targetHandles(query)
        let conversations: [EngineConversationSnapshot]
        var warnings: [String] = []
        if let indexStore {
            let ids = Set(try indexStore.conversationGuids(matchingHandles: handles))
            conversations = ids.isEmpty ? [] : try await engine.listConversations(matchingIDs: ids)
            let missing = ids.subtracting(conversations.map(\.id))
            warnings = missing.sorted().map { "Conversation \($0) could not be loaded." }
        } else {
            let keys = Set(handles.flatMap(MessagesHandle.keys))
            conversations = try await engine.listConversations().filter { Self.matches($0, handleKeys: keys) }
        }
        let renderer = MessagesReadRendering(engine: engine)
        let ordered = MessagesReadService.newestFirst(conversations, options: MessagesReadOptions())
        let participants = ordered.map { renderer.participants($0) }
        let names = try participantNames(participants.flatMap { $0 })
        let items = zip(ordered, participants).map { conversation, recipients in
            WhoConversationItem(
                id: conversation.id, type: conversation.type, title: conversation.title,
                participants: recipients.map { $0.named(names[$0.handle]) },
                lastMessageAt: conversation.timestamp.map(MessagesFormatting.timestampString),
                unread: conversation.isUnread || conversation.isMarkedUnread,
                error: conversation.loadError
            )
        }
        warnings += ordered.compactMap { conversation in
            conversation.loadError.map { Self.warning(conversation.id, error: $0) }
        }
        return output(
            items,
            meta: SmithMeta(
                command: "messages who", contactsAccess: contactResolver.authorizationStatus().rawValue,
                partial: !warnings.isEmpty, warnings: warnings
            )
        )
    }

    struct Target {
        let conversation: EngineConversationSnapshot
        let handles: Set<String>
    }

    func resolveOptionalTarget(_ query: String?) async throws -> Target? {
        guard let query else { return nil }
        return try await resolveTarget(query)
    }

    func resolveTarget(_ query: String) async throws -> Target {
        if let exact = try await engine.listConversations(matchingIDs: [query]).first {
            return Target(conversation: exact, handles: [])
        }
        if query.split(separator: ";", maxSplits: 2).count == 3 {
            throw Self.conversationNotFound
        }
        let handles: Set<String>
        do {
            handles = try targetHandles(query)
        } catch let error as SmithError where error.exitCode == .notFound {
            throw Self.conversationNotFound
        }
        let indexedIDs = Set(try indexStore?.conversationGuids(matchingHandles: handles) ?? [])
        let keys = Set(handles.flatMap(MessagesHandle.keys))
        var matches = try await engine.listConversations().filter {
            indexedIDs.contains($0.id) || Self.matches($0, handleKeys: keys)
        }
        let missing = indexedIDs.subtracting(matches.map(\.id))
        if !missing.isEmpty {
            matches += try await engine.listConversations(matchingIDs: missing)
        }
        guard let match = matches.first else { throw Self.conversationNotFound }
        guard matches.count == 1 else {
            let candidates = matches.sorted { $0.id < $1.id }.map {
                SmithCandidate(id: $0.id, displayName: $0.title ?? $0.id, handles: $0.participants.map(\.handle))
            }
            throw SmithError(
                code: "ambiguous_target", message: "Multiple Conversations matched the target.",
                exitCode: .ambiguousTarget, candidates: candidates
            )
        }
        return Target(conversation: match, handles: handles)
    }

    private func targetHandles(_ query: String) throws -> Set<String> {
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if MessagesHandle.looksLikeHandle(cleaned) {
            return [contactResolver.normalizeHandle(cleaned)]
        }
        let card = try contactResolver.resolveByName(cleaned)
        return Set(card.phoneHandles + card.emailHandles)
    }

    private static func matches(_ conversation: EngineConversationSnapshot, handleKeys: Set<String>) -> Bool {
        conversation.participants.contains {
            !$0.isSelf && !handleKeys.isDisjoint(with: MessagesHandle.keys($0.handle))
        }
    }

    func resolveSender(_ from: String?, target: Target?) throws -> MessageSenderFilter {
        switch from {
        case nil: return MessageSenderFilter()
        case "me": return MessageSenderFilter(fromMe: true)
        case "others": return MessageSenderFilter(fromMe: false)
        case "target":
            guard let target else { throw Self.usageError("--from target requires a Conversation target.") }
            if !target.handles.isEmpty {
                return MessageSenderFilter(fromMe: false, handles: target.handles)
            }
            let others = Set(target.conversation.participants.filter { !$0.isSelf }.map(\.handle))
            guard others.count == 1 else {
                throw Self.usageError("--from target requires a Handle, Contact Card, or one-to-one Conversation.")
            }
            return MessageSenderFilter(fromMe: false, handles: Set(others.map(contactResolver.normalizeHandle)))
        default: throw Self.usageError("--from must be me, others, or target.")
        }
    }

    func participantNames(_ participants: [MessageParticipant]) throws -> [String: String] {
        let handles = SmithDeduplication.deduplicate(participants.map(\.handle), by: \.self)
        return try contactResolver.resolveHandles(handles).reduce(into: [:]) { names, resolution in
            names[resolution.rawHandle] = resolution.contact?.displayName
        }
    }

    static func readWarnings(
        _ loaded: MessagesReadService.LoadedConversation, messages: [EngineMessageSnapshot]
    ) -> [String] {
        if let error = loaded.error { return [warning(loaded.snapshot.id, error: error)] }
        return messages.compactMap { message in
            message.decodeError.map { "Message \(message.id) could not be decoded (\($0.code)): \($0.message)" }
        }
    }

    static func warning(_ conversationID: String, error: ConversationInlineError) -> String {
        "Conversation \(conversationID) could not be read (\(error.code)): \(error.message)"
    }

    func output<Item>(
        _ items: [Item], meta: SmithMeta
    ) -> MessagesReadOutput<Item> where Item: Codable & Sendable & Equatable {
        MessagesReadOutput(
            meta: meta, results: items, exitCode: meta.partial ? .runtimeOrUncertainFailure : .success
        )
    }

    static func positive(_ value: Int, flag: String) throws -> Int {
        guard value > 0 else { throw usageError("\(flag) must be at least 1.") }
        return value
    }

    static func usageError(_ message: String) -> SmithError {
        SmithError(code: "usage_error", message: message, exitCode: .usageError)
    }

    private static var conversationNotFound: SmithError {
        SmithError(code: "conversation_not_found", message: "No Conversation matched the target.", exitCode: .notFound)
    }
}
