import Foundation
import SmithCore
import SmithIdentity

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
            throw SmithError(code: "usage_error", message: "--limit must be at least 1.", exitCode: .usageError)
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
            participants: participants.map { $0.named(names[$0.handle]) },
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
