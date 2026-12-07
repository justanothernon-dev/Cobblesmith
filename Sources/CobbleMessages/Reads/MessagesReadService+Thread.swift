import Foundation
import SmithCore
import SmithIdentity

extension MessagesReadService {
    public func thread(
        _ options: MessagesThreadOptions
    ) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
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
            maxTimestamp: window.before,
            cursor: window.cursor,
            minTurnCount: options.all || limit != nil ? nil : MessagesReadService.defaultTurnCount,
            minLineCount: limit,
            senderFilter: sender,
            historyChanges: window.since != nil ? .lookUp : .off
        )
        let loaded = await load(target.conversation, request: historyRequest)
        let withinWindow = loaded.messages.filter { message in
            message.isDisplayable && window.contains(message)
                && (context.map {
                    message.isActive(from: $0, to: window.before, includeChanges: window.since != nil)
                } ?? true)
        }
        let turns = MessagesReadService.groupTurns(withinWindow).map { messages in
            messages.filter { sender.includes($0) && $0.decodeError == nil }
        }.filter { !$0.isEmpty }
        let page = Self.threadPage(turns, limit: limit, all: options.all)
        let resolved = resolveNames(
            MessagesReadRendering.handles(loaded.snapshot, messages: page.groups.flatMap { $0 })
        )
        let renderer = MessagesReadRendering(engine: engine, names: resolved.names, view: options.view)
        var attachmentWarnings: [String] = []
        let item = renderer.conversation(
            loaded.snapshot, groups: page.groups, error: loaded.error, attachmentWarnings: &attachmentWarnings
        )
        let warnings = Self.readWarnings(loaded, messages: withinWindow.filter(sender.includes)) + attachmentWarnings
        return readPage([item], nextCursor: page.nextCursor, warnings: warnings, contactsAccess: resolved.access)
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
}
