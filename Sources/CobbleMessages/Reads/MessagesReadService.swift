import Foundation
import SmithCore
import SmithIdentity

/// Options controlling `unread`, `recent`, and `owe` Conversation read queries.
public struct MessagesReadOptions: Sendable, Equatable {
    public var noGroups: Bool
    public var limit: Int?
    public var since: String?
    public var before: String?
    public var cursor: String?

    public init(
        noGroups: Bool = false,
        limit: Int? = nil,
        since: String? = nil,
        before: String? = nil,
        cursor: String? = nil
    ) {
        self.noGroups = noGroups
        self.limit = limit
        self.since = since
        self.before = before
        self.cursor = cursor
    }
}

/// Passive Conversation, history, and native search reads.
public final class MessagesReadService: Sendable {
    static let defaultTurnCount = 3
    /// Fixed shared Message budget of one `unread`, `recent`, `owe`, or `thread` Conversation page.
    static let defaultPageMessageCap = 50

    let engine: any MessagesReadEngine
    let contactResolver: ContactResolver
    let now: @Sendable () -> Date

    init(
        engine: any MessagesReadEngine,
        contactResolver: ContactResolver = ContactResolver(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.engine = engine
        self.contactResolver = contactResolver
        self.now = now
    }
}

extension MessagesReadService {
    public func search(
        _ options: MessagesSearchOptions
    ) async throws -> SmithPage<MessagesOutcomeExtras, SearchHitItem> {
        guard !options.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Self.usageError("The search query must contain text.")
        }
        let limit = try Self.positive(options.limit ?? 10, flag: "--limit")
        let window = try MessageReadWindow(
            since: options.since, before: options.before, cursor: options.cursor, now: now()
        )
        let target = try await resolveOptionalTarget(options.inTarget)
        let sender = try resolveSender(options.from, target: target)
        let selection = SearchSelection(
            query: options.query, window: window, sender: sender, mediaOnly: options.mediaOnly
        )
        let matches = try await engine.fastSearch(FastSearchRequest(
            selection: selection, target: target?.conversation, limit: limit
        ))
        let hits = Array(matches.hits.prefix(limit))
        let next = matches.hits.count > limit ? hits.last.map { MessagesCursor(message: $0.message).token } : nil
        let (rendered, access) = renderHits(hits, includeReactions: target != nil)
        let targetWarnings = target?.conversation.loadError.map { [$0.message] } ?? []
        let warnings = targetWarnings + matches.warnings
        return readPage(rendered, nextCursor: next, warnings: warnings, contactsAccess: access,
                        reactionsOmitted: target == nil)
    }

    private func renderHits(
        _ hits: [FastSearchHit], includeReactions: Bool
    ) -> (items: [SearchHitItem], access: String) {
        let handles = hits.flatMap { MessagesReadRendering.handles($0.conversation, messages: [$0.message]) }
        let resolved = resolveNames(handles)
        let renderer = MessagesReadRendering(names: resolved.names, includeReactions: includeReactions)
        var items: [SearchHitItem] = []
        for hit in hits {
            let renderedMessage = renderer.makeMessage(
                hit.message, includeSender: true
            )
            items.append(SearchHitItem(
                conversationId: hit.conversation.id,
                conversationTitle: MessagesReadRendering.nonEmptyTitle(hit.conversation.title),
                message: renderedMessage
            ))
        }
        return (items, resolved.access)
    }
}

extension MessagesReadService {
    public func thread(
        _ options: MessagesThreadOptions
    ) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        let window = try MessageReadWindow(
            since: options.since, before: options.before, cursor: options.cursor, now: now()
        )
        let turns = try options.turns.map { try Self.positive($0, flag: "--turns") }
        // A time window without --turns covers every Turn inside it, paged by the Message budget.
        let requestedTurns = turns ?? (window.since != nil || window.before != nil ? nil : Self.defaultTurnCount)
        let target = try await resolveTarget(options.target)
        let sender = try resolveSender(options.from, target: target)
        let request = MessageHistoryRequest(
            minTimestamp: window.since, maxTimestamp: window.before, cursor: window.cursor,
            minTurnCount: requestedTurns, maxMessages: Self.defaultPageMessageCap, senderFilter: sender,
            historyChanges: window.since != nil ? .lookUp : .off
        )
        let loaded = try await load(target.conversation, request: request)
        let withinWindow = loaded.messages.filter(window.contains)
        let page = Self.preview(
            withinWindow, sender: sender, lines: Self.defaultPageMessageCap, turns: requestedTurns
        )
        let handles = MessagesReadRendering.handles(loaded.snapshot, messages: page.groups.flatMap { $0 })
        let resolved = resolveNames(handles)
        let renderer = MessagesReadRendering(names: resolved.names)
        let item = renderer.conversation(
            loaded.snapshot, groups: page.groups, error: loaded.error,
            olderCursor: page.truncated ? page.olderCursor : nil, includeParticipants: true
        )
        return readPage([item], nextCursor: page.olderCursor,
                        warnings: Self.readWarnings(loaded),
                        contactsAccess: resolved.access)
    }

    struct HistoryPreview {
        let groups: [[EngineMessageSnapshot]]
        let olderCursor: String?
        let truncated: Bool
    }

    static func preview(
        _ messages: [EngineMessageSnapshot], sender: MessageSenderFilter = .init(),
        lines: Int?, turns: Int?
    ) -> HistoryPreview {
        let groups = groupTurns(messages.filter(\.isDisplayable)).compactMap { turn -> [EngineMessageSnapshot]? in
            let eligible = turn.filter { sender.includes($0) }
            return eligible.isEmpty ? nil : eligible
        }
        let requested = turns.map { groups.suffix($0) } ?? groups[...]
        var remaining = lines ?? Int.max
        var kept: [[EngineMessageSnapshot]] = []
        var truncated = false
        for turn in requested.reversed() {
            let count = min(remaining, turn.count)
            if count < turn.count { truncated = true }
            if count > 0 { kept.append(Array(turn.suffix(count))) }
            remaining -= count
        }
        let hasOlder = truncated || groups.count > requested.count
        let cursor = hasOlder ? kept.last?.first.map { MessagesCursor(message: $0).token } : nil
        return HistoryPreview(groups: kept.reversed(), olderCursor: cursor, truncated: truncated)
    }

    /// Splits chronologically ordered Messages into contiguous same-sender Turns.
    static func groupTurns(_ messages: [EngineMessageSnapshot]) -> [[EngineMessageSnapshot]] {
        let ordered = messages.sorted { MessagesFormatting.MessageSortKey($0) < MessagesFormatting.MessageSortKey($1) }
        var turns: [[EngineMessageSnapshot]] = []
        for message in ordered {
            if turns.last?.last?.senderHandle == message.senderHandle {
                turns[turns.count - 1].append(message)
            } else {
                turns.append([message])
            }
        }
        return turns
    }
}
