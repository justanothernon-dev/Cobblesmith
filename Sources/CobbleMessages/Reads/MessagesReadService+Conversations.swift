import Foundation
import SmithCore
import SmithIdentity

extension MessagesReadService {
    /// Longer of the latest 15 unread Conversations and every unread one active within 5 days (all with `--all`).
    public func unread(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> MessagesReadOutput<ConversationReadItem> {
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
            loaded, window: window,
            meta: MetaSeed(command: "messages unread", nextCursor: page.nextCursor, automatedHidden: hidden,
                           extraWarnings: listing.warnings)
        )
    }

    /// Latest read or unread Conversations, optionally bounded by `--since` / `--before`.
    public func recent(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> MessagesReadOutput<ConversationReadItem> {
        let window = try ReadWindow(options: options, now: now())
        let listing = try await engine.listConversationsWithWarnings()
        var candidates = Self.newestFirst(listing.conversations, options: options).filter {
            guard let stamp = $0.timestamp else { return window.since == nil && window.upper == nil }
            return stamp >= (window.since ?? .distantPast) && stamp <= (window.upper ?? .distantFuture)
        }
        let beforeFiltering = candidates.count
        if options.noAutomated { candidates.removeAll(where: Self.isAutomated) }
        let page = try Self.page(candidates, options: options, defaultLimit: Self.recentDefaultCount)
        let loaded = await load(page.items, window: window)
        return render(
            loaded, window: window,
            meta: MetaSeed(command: "messages recent", nextCursor: page.nextCursor,
                           automatedHidden: beforeFiltering - candidates.count, extraWarnings: listing.warnings)
        )
    }

    /// Latest Conversations where another party sent the newest non-reaction Message.
    public func owe(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> MessagesReadOutput<ConversationReadItem> {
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
        let meta = MetaSeed(
            command: "messages owe",
            nextCursor: nextCursor,
            automatedHidden: automatedHidden,
            extraWarnings: listing.warnings
        )
        return render(owed, window: window, meta: meta)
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
        let command: String
        var nextCursor: String?
        var automatedHidden: Int?
        var extraWarnings: [String] = []
    }

    private func load(
        _ conversations: [EngineConversationSnapshot],
        window: ReadWindow
    ) async -> [LoadedConversation] {
        let request = MessageHistoryRequest(
            minTimestamp: window.lower, maxTimestamp: window.upper, minTurnCount: Self.defaultTurnCount
        )
        var loaded: [LoadedConversation] = []
        for conversation in conversations {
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
        meta seed: MetaSeed
    ) -> MessagesReadOutput<ConversationReadItem> {
        var attachmentWarnings: [String] = []
        let drafts = loaded.map { makeItem($0, window: window, attachmentWarnings: &attachmentWarnings) }
        let handles = SmithDeduplication.deduplicate(drafts.flatMap { $0.participants.map(\.handle) }, by: \.self)
        let resolutions = (try? contactResolver.resolveHandles(handles)) ?? []
        var names: [String: String] = [:]
        for resolution in resolutions {
            names[resolution.rawHandle] = resolution.contact?.displayName
        }
        let items = drafts.map { $0.namingParticipants(names) }
        let warnings = seed.extraWarnings + loaded.compactMap { entry in
            entry.error.map { "Conversation \(entry.snapshot.id) could not be read (\($0.code)): \($0.message)" }
        } + attachmentWarnings
        let contactsAccess = resolutions.first?.contactsAccess.rawValue
            ?? contactResolver.authorizationStatus().rawValue
        let meta = SmithMeta(
            command: seed.command,
            contactsAccess: contactsAccess,
            partial: !warnings.isEmpty,
            warnings: warnings,
            nextCursor: seed.nextCursor,
            automatedHidden: seed.automatedHidden
        )
        return MessagesReadOutput(
            meta: meta,
            results: items,
            exitCode: warnings.isEmpty ? .success : .runtimeOrUncertainFailure
        )
    }

    private func makeItem(
        _ loaded: LoadedConversation,
        window: ReadWindow,
        attachmentWarnings: inout [String]
    ) -> ConversationReadItem {
        let inWindow = loaded.messages.filter { !$0.isAction && window.contains($0.timestamp) }
        let groups = Self.groupTurns(inWindow).suffix(Self.defaultTurnCount)
        return MessagesReadRendering(engine: engine).conversation(
            loaded.snapshot, groups: Array(groups), error: loaded.error, attachmentWarnings: &attachmentWarnings
        )
    }
}
