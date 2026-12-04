import Foundation

struct MessageReadWindow {
    let since: Date?
    let before: Date?
    let cursor: MessagesCursor?

    init(since: String?, before: String?, cursor: String?, now: Date) throws {
        self.since = try since.map { try MessagesTimeParser.parse($0, now: now) }
        self.before = try before.map { try MessagesTimeParser.parse($0, now: now) }
        self.cursor = try cursor.map(MessagesCursor.init(token:))
    }

    var effectiveUpperBound: Date? {
        let cursorDate = cursor.map { Date(timeIntervalSince1970: Double($0.timestampMs) / 1000) }
        switch (before, cursorDate) {
        case let (lhs?, rhs?): return min(lhs, rhs)
        case let (lhs?, nil): return lhs
        case let (nil, rhs?): return rhs
        case (nil, nil): return nil
        }
    }

    func contains(_ message: EngineMessageSnapshot) -> Bool {
        let effectiveDate = message.editedTimestamp.map { max($0, message.timestamp) } ?? message.timestamp
        if let since, effectiveDate < since { return false }
        if let before, message.timestamp > before { return false }
        return cursor?.precedes(MessagesCursor(message: message)) ?? true
    }
}

struct MessageSenderFilter {
    let fromMe: Bool?
    let handles: Set<String>?
    private let keys: Set<String>?

    init(fromMe: Bool? = nil, handles: Set<String>? = nil) {
        self.fromMe = fromMe
        self.handles = handles
        keys = handles.map { Set($0.flatMap(MessagesHandle.keys)) }
    }

    func includes(_ message: EngineMessageSnapshot) -> Bool {
        if let fromMe, message.isFromMe != fromMe { return false }
        return keys.map { !$0.isDisjoint(with: MessagesHandle.keys(message.senderHandle)) } ?? true
    }
}

struct SearchSelection {
    let query: String
    let window: MessageReadWindow
    let sender: MessageSenderFilter
    let mediaOnly: Bool

    func includes(_ message: EngineMessageSnapshot) -> Bool {
        !message.isAction && window.contains(message) && sender.includes(message)
            && (!mediaOnly || !message.attachments.isEmpty || message.decodeError != nil)
    }
}
