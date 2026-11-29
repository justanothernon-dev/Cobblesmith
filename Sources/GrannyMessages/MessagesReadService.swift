import Foundation
import GrannyCore

/// Options controlling `unread`, `recent`, and `owe` Conversation read queries.
public struct MessagesReadOptions: Sendable, Equatable {
    public let noGroups: Bool
    public let skipReactionOnly: Bool
    public let all: Bool
    public let includeAutomated: Bool
    public let noAutomated: Bool
    public let limit: Int?
    public let since: String?
    public let before: String?
    public let contextSince: String?
    public let cursor: String?

    public init(
        noGroups: Bool = false,
        skipReactionOnly: Bool = false,
        all: Bool = false,
        includeAutomated: Bool = false,
        noAutomated: Bool = false,
        limit: Int? = nil,
        since: String? = nil,
        before: String? = nil,
        contextSince: String? = nil,
        cursor: String? = nil
    ) {
        self.noGroups = noGroups
        self.skipReactionOnly = skipReactionOnly
        self.all = all
        self.includeAutomated = includeAutomated
        self.noAutomated = noAutomated
        self.limit = limit
        self.since = since
        self.before = before
        self.contextSince = contextSince
        self.cursor = cursor
    }
}

/// Deep Sendable facade for Wave 1 Messages conversation reads.
public struct MessagesReadService: Sendable {
    static let unreadDefaultCount = 15
    static let unreadActiveWindow: TimeInterval = 5 * 86_400
    static let recentDefaultCount = 15
    static let oweDefaultCount = 10
    static let defaultTurnCount = 2

    private let engine: any MessagesReadEngine
    private let contactResolver: ContactResolver
    private let now: @Sendable () -> Date

    public init(
        engine: any MessagesReadEngine,
        contactResolver: ContactResolver = ContactResolver(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.engine = engine
        self.contactResolver = contactResolver
        self.now = now
    }

    /// Longer of the latest 15 unread Conversations and every unread one active within 5 days (all with `--all`).
    public func unread(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> MessagesReadOutput<ConversationReadItem> {
        let window = try ReadWindow(options: options, now: now())
        let listing = try await listConversations()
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
        let listing = try await listConversations()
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
        let listing = try await listConversations()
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

    private func listConversations() async throws -> ConversationListingResult {
        if let accelerated = engine as? any MessagesAcceleratedReadEngine {
            return try await accelerated.listConversationsWithWarnings()
        }
        return ConversationListingResult(conversations: try await engine.listConversations(), warnings: [])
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
            if let request, let accelerated = engine as? any MessagesAcceleratedReadEngine {
                messages = try await accelerated.listMessages(conversationId: conversation.id, request: request)
            } else {
                messages = try await engine.listMessages(conversationId: conversation.id)
            }
            return LoadedConversation(snapshot: conversation, messages: messages, error: nil)
        } catch let error as GrannyError {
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
        let handles = GrannyDeduplication.deduplicate(drafts.flatMap { $0.participants.map(\.handle) }, by: \.self)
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
        let meta = GrannyMeta(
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

// MARK: - Selection rules

extension MessagesReadService {
    struct ReadWindow {
        let now: Date
        let lower: Date
        let since: Date?
        let upper: Date?

        init(options: MessagesReadOptions, now: Date) throws {
            self.now = now
            let explicitContext = try options.contextSince.map { try MessagesTimeParser.parse($0, now: now) }
            let defaultContext = try MessagesTimeParser.parse("5d", now: now)
            since = try options.since.map { try MessagesTimeParser.parse($0, now: now) }
            upper = try options.before.map { try MessagesTimeParser.parse($0, now: now) }
            switch (since, explicitContext) {
            case let (sinceDate?, contextDate?):
                lower = max(sinceDate, contextDate)
            case let (sinceDate?, nil):
                lower = sinceDate
            case let (nil, contextDate?):
                lower = contextDate
            case (nil, nil):
                lower = defaultContext
            }
        }

        func contains(_ date: Date) -> Bool {
            date >= lower && date <= (upper ?? .distantFuture)
        }
    }

    struct Page {
        let items: [EngineConversationSnapshot]
        let nextCursor: String?
    }

    static func newestFirst(
        _ conversations: [EngineConversationSnapshot],
        options: MessagesReadOptions
    ) -> [EngineConversationSnapshot] {
        conversations
            .filter { !options.noGroups || $0.type != "group" }
            .sorted { lhs, rhs in
                MessagesCursor(conversation: lhs).precedes(MessagesCursor(conversation: rhs))
            }
    }

    static func page(
        _ candidates: [EngineConversationSnapshot],
        options: MessagesReadOptions,
        defaultLimit: Int
    ) throws -> Page {
        let limit = try resolvedLimit(options, defaultLimit: defaultLimit)
        let remaining = try afterCursor(candidates, cursor: options.cursor)
        let items = Array(remaining.prefix(limit))
        let nextCursor = remaining.count > limit ? items.last.map { MessagesCursor(conversation: $0).token } : nil
        return Page(items: items, nextCursor: nextCursor)
    }

    static func afterCursor(
        _ candidates: [EngineConversationSnapshot],
        cursor token: String?
    ) throws -> [EngineConversationSnapshot] {
        guard let token else { return candidates }
        let cursor = try MessagesCursor(token: token)
        return candidates.filter { cursor.precedes(MessagesCursor(conversation: $0)) }
    }

    static func resolvedLimit(_ options: MessagesReadOptions, defaultLimit: Int) throws -> Int {
        guard let limit = options.limit else { return defaultLimit }
        guard limit > 0 else {
            throw GrannyError(code: "usage_error", message: "--limit must be at least 1.", exitCode: .usageError)
        }
        return limit
    }

    static func isReactionOnly(_ conversation: EngineConversationSnapshot) -> Bool {
        conversation.lastActivityIsReactionOnly && !conversation.isMarkedUnread
    }

    // `unread` and `owe` keep manually marked-unread Conversations even from automated senders.
    static func hidesAutomated(_ conversation: EngineConversationSnapshot, _ options: MessagesReadOptions) -> Bool {
        !options.includeAutomated && !conversation.isMarkedUnread && isAutomated(conversation)
    }

    static func isAutomated(_ conversation: EngineConversationSnapshot) -> Bool {
        guard conversation.type != "group" else { return false }
        let others = conversation.participants.filter { !$0.isSelf }.map(\.handle)
        return !others.isEmpty && others.allSatisfy(MessagesFormatting.isAutomatedHandle)
    }

    /// Reactions arrive as action Messages and never change the last speaker.
    static func otherPartySpokeLast(_ messages: [EngineMessageSnapshot]) -> Bool {
        let newest = messages.filter { !$0.isAction }.max {
            MessagesFormatting.MessageSortKey($0) < MessagesFormatting.MessageSortKey($1)
        }
        return newest.map { !$0.isFromMe } ?? false
    }

    /// Splits chronological Messages into contiguous same-sender Turns.
    static func groupTurns(_ messages: [EngineMessageSnapshot]) -> [[EngineMessageSnapshot]] {
        let ordered = messages.sorted { MessagesFormatting.MessageSortKey($0) < MessagesFormatting.MessageSortKey($1) }
        var turns: [[EngineMessageSnapshot]] = []
        for message in ordered {
            if let lastSender = turns.last?.last?.senderHandle, lastSender == message.senderHandle {
                turns[turns.count - 1].append(message)
            } else {
                turns.append([message])
            }
        }
        return turns
    }
}

extension ConversationReadItem {
    func namingParticipants(_ names: [String: String]) -> ConversationReadItem {
        ConversationReadItem(
            id: id,
            type: type,
            title: title,
            unread: unread,
            unreadCount: unreadCount,
            markedUnread: markedUnread,
            reactionOnly: reactionOnly,
            automated: automated,
            windowEmpty: windowEmpty,
            participants: participants.map {
                $0.named(names[$0.handle])
            },
            turns: turns,
            error: error
        )
    }
}

extension MessageParticipant {
    func named(_ name: String?) -> MessageParticipant {
        MessageParticipant(handle: handle, name: name, isSelf: isSelf)
    }
}
