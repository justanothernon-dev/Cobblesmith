import Foundation
import SmithCore
import SmithIdentity

/// Options controlling `cobble messages list`: every filter combines by AND before the limit applies.
public struct MessagesListOptions: Sendable, Equatable {
    /// Currently unread or manually marked unread.
    public var unread: Bool
    /// Another person sent the last original Message in the window; automated 1:1 senders are skipped.
    public var owe: Bool
    /// A Handle or one Contact Card name; direct and group Conversations where they are a member.
    public var with: String?
    public var noGroups: Bool
    public var limit: Int?
    public var since: String?
    public var before: String?
    public var cursor: String?

    public init(
        unread: Bool = false,
        owe: Bool = false,
        with: String? = nil,
        noGroups: Bool = false,
        limit: Int? = nil,
        since: String? = nil,
        before: String? = nil,
        cursor: String? = nil
    ) {
        self.unread = unread
        self.owe = owe
        self.with = with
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
    /// Fixed Message budget of one Conversation's preview on `list` or one `get` page.
    static let defaultPageMessageCap = 50
    static let maxListLimit = 100
    /// One-shot output ceiling before base64, matching the Semantic Index scan, so a host frame stays far
    /// below the 32 MiB socket limit. Whole items are kept; the rest moves to `nextCursor`.
    static let pageByteBudget = SQLiteChatStore.defaultSemanticScanMaxBytes

    let engine: any MessagesReadEngine
    let contactResolver: ContactResolver
    let now: @Sendable () -> Date
    let byteBudget: Int

    init(
        engine: any MessagesReadEngine,
        contactResolver: ContactResolver = ContactResolver(),
        now: @escaping @Sendable () -> Date = Date.init,
        byteBudget: Int = MessagesReadService.pageByteBudget
    ) {
        self.engine = engine
        self.contactResolver = contactResolver
        self.now = now
        self.byteBudget = byteBudget
    }
}

extension MessagesReadService {
    public func search(
        _ options: MessagesSearchOptions
    ) async throws -> SmithPage<MessagesOutcomeExtras, SearchHitItem> {
        guard !options.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Self.usageError("The search query must contain text.")
        }
        let limit = try Self.bounded(options.limit ?? 10, flag: "--limit", max: Self.maxListLimit)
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
        let (rendered, access) = renderHits(hits, includeReactions: target != nil)
        let kept = try Self.fitting(rendered, budget: byteBudget)
        let clipped = kept.count < rendered.count || matches.hits.count > limit
        let next = clipped ? hits[kept.count - 1].message : nil
        let targetWarnings = target?.conversation.loadError.map { [$0.message] } ?? []
        let warnings = targetWarnings + matches.warnings
        return readPage(Array(rendered.prefix(kept.count)), nextCursor: next.map { MessagesCursor(message: $0).token },
                        warnings: warnings, contactsAccess: access, reactionsOmitted: target == nil)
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
    public func get(
        _ options: MessagesGetOptions
    ) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        let window = try MessageReadWindow(
            since: options.since, before: options.before, cursor: options.cursor, now: now()
        )
        let turns = try options.limit.map {
            try Self.bounded($0, flag: "--limit", max: Self.defaultPageMessageCap)
        }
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
        let fitted = try fit(page) { groups, clipped in
            renderer.conversation(loaded.snapshot, groups: groups, error: loaded.error, clipped: clipped,
                                  detailed: true)
        }
        return readPage([fitted.item], nextCursor: fitted.nextCursor,
                        warnings: Self.readWarnings(loaded),
                        contactsAccess: resolved.access)
    }

    /// Drops the oldest Messages, whole ones only, until the `get` item fits the byte budget; the next page then
    /// starts before the oldest kept Message. A single Message over the budget is a typed error.
    private func fit(
        _ page: HistoryPreview, render: ([[EngineMessageSnapshot]], Bool) -> ConversationReadItem
    ) throws -> (item: ConversationReadItem, nextCursor: String?) {
        var groups = page.groups
        var clipped = page.truncated
        var nextCursor = page.olderCursor
        var item = render(groups, clipped)
        while try Self.encodedSize(item) > byteBudget {
            guard groups.joined().count > 1 else {
                throw SmithError(code: "page_too_large", message: "One Message exceeds the output budget.",
                                 exitCode: .runtimeOrUncertainFailure, retrySafe: true,
                                 hint: "Read the Message in Messages; it is too large to return.")
            }
            groups[0].removeFirst()
            if groups[0].isEmpty { groups.removeFirst() }
            clipped = true
            nextCursor = groups.first?.first.map { MessagesCursor(message: $0).token }
            item = render(groups, clipped)
        }
        return (item, nextCursor)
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

extension MessagesReadService {
    static func bounded(_ value: Int, flag: String, max: Int) throws -> Int {
        guard (1...max).contains(value) else { throw usageError("\(flag) must be between 1 and \(max).") }
        return value
    }

    /// The leading items whose encoded size fits `pageByteBudget` (at least one, or a typed error naming it).
    static func encodedSize(_ item: some Encodable) throws -> Int {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(item).count
    }

    static func fitting<Item: Encodable>(_ items: [Item], budget: Int = pageByteBudget) throws -> ArraySlice<Item> {
        var used = 0
        for (index, item) in items.enumerated() {
            used += try encodedSize(item) + 1
            if used > budget {
                guard index > 0 else {
                    throw SmithError(code: "page_too_large", message: "One result exceeds the output budget.",
                                     exitCode: .runtimeOrUncertainFailure, retrySafe: true,
                                     hint: "Narrow the read with --since, --before or a smaller --limit.")
                }
                return items[..<index]
            }
        }
        return items[...]
    }
}
