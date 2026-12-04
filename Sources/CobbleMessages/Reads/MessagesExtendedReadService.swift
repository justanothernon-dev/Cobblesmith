import Foundation
import SmithCore
import SmithIdentity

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
        let clock = now()
        let window = try MessageReadWindow(
            since: options.since, before: options.before, cursor: options.cursor, now: clock
        )
        let context = try threadContext(options, now: clock)
        let limit = try options.lines.map { try Self.positive($0, flag: "--lines") }
        let target = try await resolveTarget(options.target)
        let sender = try resolveSender(options.from, target: target)
        let effectiveLower: Date? = switch (window.since, context) {
        case let (lhs?, rhs?): max(lhs, rhs)
        case let (lhs?, nil): lhs
        case let (nil, rhs?): rhs
        case (nil, nil): nil
        }
        let historyRequest = MessageHistoryRequest(
            minTimestamp: effectiveLower,
            maxTimestamp: window.effectiveUpperBound,
            cursor: window.cursor,
            minTurnCount: options.all || limit != nil ? nil : MessagesReadService.defaultTurnCount,
            minLineCount: limit,
            senderFilter: sender
        )
        let loaded = await load(target.conversation, request: historyRequest)
        let withinWindow = loaded.messages.filter { message in
            !message.isAction && window.contains(message)
                && (context.map { message.timestamp >= $0 } ?? true)
        }
        let turns = MessagesReadService.groupTurns(withinWindow).map { messages in
            messages.filter { sender.includes($0) && $0.decodeError == nil }
        }.filter { !$0.isEmpty }
        let page = Self.threadPage(turns, limit: limit, all: options.all)
        let renderer = MessagesReadRendering(engine: engine)
        var attachmentWarnings: [String] = []
        let item = renderer.conversation(
            loaded.snapshot, groups: page.groups, error: loaded.error, attachmentWarnings: &attachmentWarnings
        )
        let names = try participantNames(item.participants)
        let warnings = Self.readWarnings(loaded, messages: withinWindow.filter(sender.includes)) + attachmentWarnings
        return output(
            [item.namingParticipants(names)],
            meta: SmithMeta(
                command: "messages thread", contactsAccess: contactResolver.authorizationStatus().rawValue,
                partial: !warnings.isEmpty, warnings: warnings, nextCursor: page.nextCursor
            )
        )
    }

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
        if let accelerated = engine as? any MessagesAcceleratedReadEngine {
            let fast = try await accelerated.fastSearch(FastSearchRequest(
                selection: selection, target: target?.conversation, filter: filter, limit: limit
            ))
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
}

extension MessagesExtendedReadService {
    private struct Target {
        let conversation: EngineConversationSnapshot
        let handles: Set<String>
    }

    private func resolveOptionalTarget(_ query: String?) async throws -> Target? {
        guard let query else { return nil }
        return try await resolveTarget(query)
    }

    private func resolveTarget(_ query: String) async throws -> Target {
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

    private func resolveSender(_ from: String?, target: Target?) throws -> MessageSenderFilter {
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

    private func threadContext(_ options: MessagesThreadOptions, now: Date) throws -> Date? {
        if let context = options.contextSince {
            return try MessagesTimeParser.parse(context, now: now)
        }
        guard !options.all, options.lines == nil, options.since == nil, options.before == nil else { return nil }
        return try MessagesTimeParser.parse("5d", now: now)
    }

    private static func threadPage(
        _ turns: [[EngineMessageSnapshot]], limit: Int?, all: Bool
    ) -> (groups: [[EngineMessageSnapshot]], nextCursor: String?) {
        let totalMessages = turns.reduce(0) { $0 + $1.count }
        let groups: [[EngineMessageSnapshot]]
        if let limit {
            var skip = max(0, totalMessages - limit)
            groups = turns.compactMap { turn in
                let drop = min(skip, turn.count)
                skip -= drop
                return drop == turn.count ? nil : Array(turn.dropFirst(drop))
            }
        } else {
            groups = all ? turns : Array(turns.suffix(MessagesReadService.defaultTurnCount))
        }
        let hasMore = totalMessages > groups.reduce(0) { $0 + $1.count }
        let next = hasMore ? groups.first?.first.map { MessagesCursor(message: $0).token } : nil
        return (groups, next)
    }

    private func participantNames(_ participants: [MessageParticipant]) throws -> [String: String] {
        let handles = SmithDeduplication.deduplicate(participants.map(\.handle), by: \.self)
        return try contactResolver.resolveHandles(handles).reduce(into: [:]) { names, resolution in
            names[resolution.rawHandle] = resolution.contact?.displayName
        }
    }

    private func load(
        _ conversation: EngineConversationSnapshot,
        request: MessageHistoryRequest? = nil
    ) async -> MessagesReadService.LoadedConversation {
        await MessagesReadService(engine: engine, contactResolver: contactResolver, now: now)
            .load(conversation, request: request)
    }

    private static func readWarnings(
        _ loaded: MessagesReadService.LoadedConversation, messages: [EngineMessageSnapshot]
    ) -> [String] {
        if let error = loaded.error { return [warning(loaded.snapshot.id, error: error)] }
        return messages.compactMap { message in
            message.decodeError.map { "Message \(message.id) could not be decoded (\($0.code)): \($0.message)" }
        }
    }

    private static func warning(_ conversationID: String, error: ConversationInlineError) -> String {
        "Conversation \(conversationID) could not be read (\(error.code)): \(error.message)"
    }

    private func output<Item>(
        _ items: [Item], meta: SmithMeta
    ) -> MessagesReadOutput<Item> where Item: Codable & Sendable & Equatable {
        MessagesReadOutput(
            meta: meta, results: items, exitCode: meta.partial ? .runtimeOrUncertainFailure : .success
        )
    }

    private static func positive(_ value: Int, flag: String) throws -> Int {
        guard value > 0 else { throw usageError("\(flag) must be at least 1.") }
        return value
    }

    private static func usageError(_ message: String) -> SmithError {
        SmithError(code: "usage_error", message: message, exitCode: .usageError)
    }

    private static var conversationNotFound: SmithError {
        SmithError(code: "conversation_not_found", message: "No Conversation matched the target.", exitCode: .notFound)
    }
}

extension MessagesExtendedReadService {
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
        let sqlite = indexStore as? SQLiteChatStore
        let chats = ids.isEmpty || filter.conversationGuid != nil
            ? nil
            : try sqlite.map { Set(try $0.indexedSearchRows(matching: filter).rows.map(\.conversationGuid)) }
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
