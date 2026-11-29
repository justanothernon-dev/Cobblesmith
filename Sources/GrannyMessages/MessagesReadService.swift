import Foundation
import GrannyCore

/// Options controlling `unread`, `recent`, and `owe` Conversation read queries.
public struct MessagesReadOptions: Sendable, Equatable {
    public let noGroups: Bool
    public let skipReactionOnly: Bool
    public let all: Bool
    public let includeAutomated: Bool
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
        var candidates = Self.newestFirst(try await engine.listConversations(), options: options)
            .filter { $0.isUnread || $0.isMarkedUnread }
        if options.skipReactionOnly {
            candidates = candidates.filter { !Self.isReactionOnly($0) }
        }
        if !options.all {
            let activeCutoff = window.now.addingTimeInterval(-Self.unreadActiveWindow)
            let activeCount = candidates.prefix { ($0.timestamp ?? .distantPast) >= activeCutoff }.count
            candidates = Array(candidates.prefix(max(Self.unreadDefaultCount, activeCount)))
        }
        let page = try Self.page(candidates, options: options, defaultLimit: candidates.count)
        let loaded = await load(page.items)
        return render(loaded, window: window, meta: MetaSeed(command: "messages unread", nextCursor: page.nextCursor))
    }

    /// Latest read or unread Conversations, optionally bounded by `--since` / `--before`.
    public func recent(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> MessagesReadOutput<ConversationReadItem> {
        let window = try ReadWindow(options: options, now: now())
        let candidates = Self.newestFirst(try await engine.listConversations(), options: options).filter {
            guard let stamp = $0.timestamp else { return window.since == nil && window.upper == nil }
            return stamp >= (window.since ?? .distantPast) && stamp <= (window.upper ?? .distantFuture)
        }
        let page = try Self.page(candidates, options: options, defaultLimit: Self.recentDefaultCount)
        let loaded = await load(page.items)
        return render(loaded, window: window, meta: MetaSeed(command: "messages recent", nextCursor: page.nextCursor))
    }

    /// Latest Conversations where another party sent the newest non-reaction Message.
    public func owe(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> MessagesReadOutput<ConversationReadItem> {
        let window = try ReadWindow(options: options, now: now())
        let limit = try Self.resolvedLimit(options, defaultLimit: Self.oweDefaultCount)
        let candidates = try Self.afterCursor(
            Self.newestFirst(try await engine.listConversations(), options: options),
            cursor: options.cursor
        )
        var owed: [LoadedConversation] = []
        var skippedAutomated = 0
        var nextCursor: String?
        for conversation in candidates {
            if owed.count == limit {
                nextCursor = owed.last.map { MessagesCursor(conversation: $0.snapshot).token }
                break
            }
            let loaded = await load(conversation)
            if loaded.error == nil && !Self.otherPartySpokeLast(loaded.messages) {
                continue
            }
            if !options.includeAutomated && Self.isAutomated(conversation) {
                skippedAutomated += 1
                continue
            }
            owed.append(loaded)
        }
        let meta = MetaSeed(
            command: "messages owe",
            nextCursor: nextCursor,
            skippedAutomated: options.includeAutomated ? nil : skippedAutomated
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
        var skippedAutomated: Int?
    }

    private func load(_ conversations: [EngineConversationSnapshot]) async -> [LoadedConversation] {
        var loaded: [LoadedConversation] = []
        for conversation in conversations {
            loaded.append(await load(conversation))
        }
        return loaded
    }

    private func load(_ conversation: EngineConversationSnapshot) async -> LoadedConversation {
        if let loadError = conversation.loadError {
            return LoadedConversation(snapshot: conversation, messages: [], error: loadError)
        }
        do {
            let messages = try await engine.listMessages(conversationId: conversation.id)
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
        let drafts = loaded.map { makeItem($0, window: window) }
        let handles = GrannyDeduplication.deduplicate(drafts.flatMap { $0.participants.map(\.handle) }, by: \.self)
        let resolutions = (try? contactResolver.resolveHandles(handles)) ?? []
        var names: [String: String] = [:]
        for resolution in resolutions {
            names[resolution.rawHandle] = resolution.contact?.displayName
        }
        let items = drafts.map { $0.namingParticipants(names) }
        let warnings = loaded.compactMap { entry in
            entry.error.map { "Conversation \(entry.snapshot.id) could not be read (\($0.code)): \($0.message)" }
        }
        let meta = GrannyMeta(
            command: seed.command,
            contactsAccess: resolutions.first?.contactsAccess.rawValue,
            partial: !warnings.isEmpty,
            warnings: warnings,
            nextCursor: seed.nextCursor,
            skippedAutomated: seed.skippedAutomated
        )
        return MessagesReadOutput(
            meta: meta,
            results: items,
            exitCode: warnings.isEmpty ? .success : .runtimeOrUncertainFailure
        )
    }

    private func makeItem(_ loaded: LoadedConversation, window: ReadWindow) -> ConversationReadItem {
        let snapshot = loaded.snapshot
        var participants = snapshot.participants.map { MessageParticipant(handle: $0.handle, isSelf: $0.isSelf) }
        var turns: [MessageTurn] = []
        var windowEmpty = false
        if loaded.error == nil {
            let inWindow = loaded.messages.filter { !$0.isAction && window.contains($0.timestamp) }
            let grouped = Self.groupTurns(inWindow).suffix(Self.defaultTurnCount)
            windowEmpty = inWindow.isEmpty
            turns = grouped.map(makeTurn)
            for message in grouped.joined() {
                participants.append(MessageParticipant(handle: message.senderHandle, isSelf: message.isFromMe))
                participants += message.reactions.map { MessageParticipant(handle: $0.participantHandle) }
            }
        }
        return ConversationReadItem(
            id: snapshot.id,
            type: snapshot.type,
            title: snapshot.title,
            unread: snapshot.isUnread || snapshot.isMarkedUnread,
            unreadCount: snapshot.unreadCount > 0 ? snapshot.unreadCount : nil,
            markedUnread: snapshot.isMarkedUnread,
            reactionOnly: Self.isReactionOnly(snapshot),
            automated: Self.isAutomated(snapshot),
            windowEmpty: windowEmpty,
            participants: GrannyDeduplication.deduplicate(participants),
            turns: turns,
            error: loaded.error
        )
    }

    private func makeTurn(_ messages: [EngineMessageSnapshot]) -> MessageTurn {
        MessageTurn(
            sender: messages[0].senderHandle,
            timestamp: MessagesFormatting.timestampString(messages[0].timestamp),
            messages: messages.map(makeMessage)
        )
    }

    private func makeMessage(_ message: EngineMessageSnapshot) -> MessageItem {
        MessageItem(
            id: message.id,
            timestamp: MessagesFormatting.timestampString(message.timestamp),
            text: message.text,
            attachments: message.attachments.map(makeAttachment),
            reactions: message.reactions.map {
                MessageReactionItem(
                    emoji: MessagesFormatting.emoji(forReactionKey: $0.reactionKey, isEmoji: $0.isEmoji),
                    sender: $0.participantHandle
                )
            },
            threadRootId: message.linkedMessageId,
            editedAt: message.editedTimestamp.map(MessagesFormatting.timestampString),
            isDeleted: message.isDeleted
        )
    }

    private func makeAttachment(_ attachment: EngineAttachmentSnapshot) -> MessageAttachmentItem {
        let resolution = (try? engine.resolveAttachmentPath(attachmentId: attachment.id, srcURL: attachment.srcURL))
            ?? AttachmentPathResolution(path: nil, loading: attachment.isLoading)
        return MessageAttachmentItem(
            id: attachment.id,
            type: attachment.type,
            path: resolution.path,
            mime: attachment.mimeType,
            fileName: attachment.fileName,
            fileSize: attachment.fileSize,
            voiceNote: attachment.isVoiceNote,
            loading: resolution.path == nil && (resolution.loading || attachment.isLoading)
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
            let contextStart = try MessagesTimeParser.parse(options.contextSince ?? "5d", now: now)
            since = try options.since.map { try MessagesTimeParser.parse($0, now: now) }
            upper = try options.before.map { try MessagesTimeParser.parse($0, now: now) }
            lower = since ?? contextStart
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

    static func isAutomated(_ conversation: EngineConversationSnapshot) -> Bool {
        guard conversation.type != "group" else { return false }
        let others = conversation.participants.filter { !$0.isSelf }.map(\.handle)
        return !others.isEmpty && others.allSatisfy(MessagesFormatting.isAutomatedHandle)
    }

    /// Reactions arrive as action Messages and never change the last speaker.
    static func otherPartySpokeLast(_ messages: [EngineMessageSnapshot]) -> Bool {
        let newest = messages.filter { !$0.isAction }.max { lhs, rhs in
            (lhs.timestamp, lhs.rowId) < (rhs.timestamp, rhs.rowId)
        }
        return newest.map { !$0.isFromMe } ?? false
    }

    /// Splits chronological Messages into contiguous same-sender Turns.
    static func groupTurns(_ messages: [EngineMessageSnapshot]) -> [[EngineMessageSnapshot]] {
        let ordered = messages.sorted { ($0.timestamp, $0.rowId) < ($1.timestamp, $1.rowId) }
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
                MessageParticipant(handle: $0.handle, name: names[$0.handle], isSelf: $0.isSelf)
            },
            turns: turns,
            error: error
        )
    }
}
