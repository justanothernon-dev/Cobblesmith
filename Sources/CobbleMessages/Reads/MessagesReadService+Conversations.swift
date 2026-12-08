import Foundation
import SmithCore
import SmithIdentity

extension MessagesReadService {
    /// Longer of the latest 15 unread Conversations and every unread one active within 5 days (all with `--all`).
    public func unread(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        let window = try ReadWindow(options: options, now: now())
        let listing = try await engine.listConversationsWithWarnings()
        var candidates = Self.newestFirst(listing.conversations, options: options)
            .filter { $0.isUnread || $0.isMarkedUnread }
        if options.skipReactionOnly {
            candidates = candidates.filter { !Self.isReactionOnly($0) }
        }
        let beforeFiltering = candidates.count
        candidates.removeAll { Self.hidesAutomated($0, options) }
        let hidden = beforeFiltering - candidates.count
        if !options.all {
            let activeCutoff = window.now.addingTimeInterval(-Self.unreadActiveWindow)
            let activeCount = candidates.prefix { ($0.timestamp ?? .distantPast) >= activeCutoff }.count
            candidates = Array(candidates.prefix(max(Self.unreadDefaultCount, activeCount)))
        }
        let page = try Self.page(candidates, options: options, defaultLimit: candidates.count)
        let loaded = await load(page.items, window: window)
        return render(
            loaded, window: window, view: options.view,
            meta: MetaSeed(nextCursor: page.nextCursor, automatedHidden: hidden, extraWarnings: listing.warnings)
        )
    }

    /// Latest read or unread Conversations, optionally bounded by `--since` / `--before`.
    public func recent(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        let window = try ReadWindow(options: options, now: now())
        let listing = try await engine.listConversationsWithWarnings()
        let changes: [String: [String: Date]]? = if let since = window.since {
            try await engine.historyChanges(since: since, before: window.upper)
        } else {
            nil
        }
        let eligible = listing.conversations.compactMap { conversation -> EngineConversationSnapshot? in
            let latestChange = changes?[conversation.id]?.values.max()
            if let stamp = conversation.timestamp {
                guard stamp <= (window.upper ?? .distantFuture),
                      stamp >= (window.since ?? .distantPast) || latestChange != nil else { return nil }
            } else {
                guard latestChange != nil || (window.since == nil && window.upper == nil) else { return nil }
            }
            return conversation.withActivityTimestamp(latestChange)
        }
        var candidates = Self.newestFirst(eligible, options: options)
        let beforeFiltering = candidates.count
        if options.noAutomated { candidates.removeAll(where: Self.isAutomated) }
        let page = try Self.page(candidates, options: options, defaultLimit: Self.recentDefaultCount)
        let loaded = await load(page.items, window: window, historyChanges: changes)
        return render(
            loaded, window: window, view: options.view,
            meta: MetaSeed(nextCursor: page.nextCursor, automatedHidden: beforeFiltering - candidates.count,
                           extraWarnings: listing.warnings)
        )
    }

    /// Latest Conversations where another party sent the newest non-reaction Message.
    public func owe(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        let window = try ReadWindow(options: options, now: now())
        let limit = try Self.resolvedLimit(options, defaultLimit: Self.oweDefaultCount)
        let listing = try await engine.listConversationsWithWarnings()
        let candidates = try Self.afterCursor(
            Self.newestFirst(listing.conversations, options: options),
            cursor: options.cursor
        )
        var owed: [LoadedConversation] = []
        var automatedHidden = 0
        var nextCursor: String?
        for conversation in candidates {
            if owed.count == limit {
                nextCursor = owed.last.map { MessagesCursor(conversation: $0.snapshot).token }
                break
            }
            // chat.db sees outgoing rows Beeper cannot map (Apple Cash, app messages); it may only drop a
            // Conversation, never add one, and ignores a `before` bound it cannot apply.
            if window.upper == nil && conversation.lastSpeakerIsSelf == true { continue }
            let loaded = await load(conversation, request: MessageHistoryRequest(
                minTimestamp: window.lower, maxTimestamp: window.upper, minTurnCount: Self.defaultTurnCount
            ))
            if loaded.error == nil && !Self.otherPartySpokeLast(loaded.messages) { continue }
            if Self.hidesAutomated(conversation, options) {
                automatedHidden += 1
                continue
            }
            owed.append(loaded)
        }
        let meta = MetaSeed(nextCursor: nextCursor, automatedHidden: automatedHidden, extraWarnings: listing.warnings)
        return render(owed, window: window, view: options.view, meta: meta)
    }
}

// MARK: - Loading and rendering

extension MessagesReadService {
    struct LoadedConversation {
        let snapshot: EngineConversationSnapshot
        let messages: [EngineMessageSnapshot]
        let error: ConversationInlineError?
    }

    struct MetaSeed {
        var nextCursor: String?
        var automatedHidden: Int?
        var extraWarnings: [String] = []
    }

    private func load(
        _ conversations: [EngineConversationSnapshot],
        window: ReadWindow,
        historyChanges: [String: [String: Date]]? = nil
    ) async -> [LoadedConversation] {
        var loaded: [LoadedConversation] = []
        for conversation in conversations {
            let request = MessageHistoryRequest(
                minTimestamp: window.lower, maxTimestamp: window.upper, minTurnCount: Self.defaultTurnCount,
                historyChanges: historyChanges.map { .known($0[conversation.id] ?? [:]) } ?? .off
            )
            loaded.append(await load(conversation, request: request))
        }
        return loaded
    }

    func load(
        _ conversation: EngineConversationSnapshot,
        request: MessageHistoryRequest? = nil
    ) async -> LoadedConversation {
        if let loadError = conversation.loadError {
            return LoadedConversation(snapshot: conversation, messages: [], error: loadError)
        }
        do {
            let messages: [EngineMessageSnapshot]
            if let request {
                messages = try await engine.listMessages(conversationId: conversation.id, request: request)
            } else {
                messages = try await engine.listMessages(conversationId: conversation.id)
            }
            return LoadedConversation(snapshot: conversation, messages: messages, error: nil)
        } catch let error as SmithError {
            let inline = ConversationInlineError(code: error.code, message: error.message)
            return LoadedConversation(snapshot: conversation, messages: [], error: inline)
        } catch {
            let inline = ConversationInlineError(code: "messages_load_failed", message: error.localizedDescription)
            return LoadedConversation(snapshot: conversation, messages: [], error: inline)
        }
    }

    private func render(
        _ loaded: [LoadedConversation],
        window: ReadWindow,
        view: OutputView,
        meta seed: MetaSeed
    ) -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        let grouped = loaded.map { Self.turnGroups($0, window: window) }
        let handles = zip(loaded, grouped).flatMap { entry, groups in
            MessagesReadRendering.handles(entry.snapshot, messages: groups.flatMap { $0 })
        }
        let resolved = resolveNames(handles)
        let renderer = MessagesReadRendering(engine: engine, names: resolved.names, view: view)
        var attachmentWarnings: [String] = []
        let items = zip(loaded, grouped).map { entry, groups in
            renderer.conversation(
                entry.snapshot, groups: groups, error: entry.error,
                fallbackLatestMessageId: Self.newestDisplayableId(entry.messages, upper: window.upper),
                attachmentWarnings: &attachmentWarnings
            )
        }
        let warnings = seed.extraWarnings + loaded.compactMap { entry in
            entry.error.map { "Conversation \(entry.snapshot.id) could not be read (\($0.code)): \($0.message)" }
        } + attachmentWarnings
        return readPage(items, nextCursor: seed.nextCursor, warnings: warnings, contactsAccess: resolved.access,
                        automatedHidden: seed.automatedHidden)
    }

    /// Fills `latestMessageId` when the context window holds no Turns, so a caller can still reply or anchor.
    private static func newestDisplayableId(_ messages: [EngineMessageSnapshot], upper: Date?) -> String? {
        messages.filter { $0.isDisplayable && $0.timestamp <= (upper ?? .distantFuture) }
            .max { MessagesFormatting.MessageSortKey($0) < MessagesFormatting.MessageSortKey($1) }?.id
    }

    private static func turnGroups(_ loaded: LoadedConversation, window: ReadWindow) -> [[EngineMessageSnapshot]] {
        let inWindow = loaded.messages.filter { $0.isDisplayable && window.contains($0) }
        return Array(groupTurns(inWindow).suffix(defaultTurnCount))
    }
}
