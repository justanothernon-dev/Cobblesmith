import Foundation
import SmithCore
import SmithIdentity

extension MessagesWatchOptions {
    /// Parses repeatable or comma-separated `--events` values; nil (no values) means every event type.
    public static func parseEventTypes(_ raw: [String]) throws -> Set<WatchEventType>? {
        let names = raw.flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
        guard !names.isEmpty else { return nil }
        return Set(try names.map { name in
            guard let type = WatchEventType(rawValue: name) else {
                throw SmithError(
                    code: "usage_error",
                    message: "Unknown --events type \"\(name)\".",
                    exitCode: .usageError,
                    hint: "Use any of: " + WatchEventType.allCases.map(\.rawValue).joined(separator: ", ")
                )
            }
            return type
        })
    }
}

/// What waits in a subscriber's inbox: a finished NDJSON line, or a Conversation event the writer still has to
/// debounce (`conversation.updated`) or order against pending updates (`conversation.deleted`).
enum WatchInboxItem: Sendable {
    case line(String)
    case conversation(EngineWatchEvent)
    case overflow(String)
}

/// The `--chat` and `--events` choices, applied before an event enters a subscriber's inbox.
struct WatchFilter: Sendable {
    let eventTypes: Set<WatchEventType>?
    let chats: Set<String>?

    func wants(_ type: WatchEventType) -> Bool {
        type == .ready || type == .warning || eventTypes?.contains(type) ?? true
    }

    /// A `conversation.deleted` still enters when only `conversation.updated` is wanted, so it can cancel that
    /// Conversation's pending update.
    func admits(_ event: EngineWatchEvent) -> Bool {
        guard chats?.contains(event.conversationId) ?? true else { return false }
        return wants(event.type) || (event.type == .conversationDeleted && wants(.conversationUpdated))
    }
}

/// One subscriber's bounded queue of frames between the engine callback (which renders and never blocks) and
/// its writer. The writer takes everything queued at once, so only a writer that stops writing lets the queue
/// fill; past `capacity` the queued frames are dropped for one terminal `watch_buffer_overflow` warning, the
/// queue closes, and `onOverflow` ends the run with exit 5 once that warning is written.
final class WatchInbox: @unchecked Sendable {
    static let capacity = 256
    static let overflowCode = "watch_buffer_overflow"
    static let overflowMessage = "This watch fell more than \(capacity) frames behind, so the queued frames were "
        + "dropped and the watch stopped. Restart it and reconcile with recent --since."

    private let lock = NSLock()
    private let overflowItem: @Sendable () -> WatchInboxItem
    private let onOverflow: @Sendable () -> Void
    private var items: [WatchInboxItem] = []
    private var waiter: CheckedContinuation<[WatchInboxItem], Never>?
    private var closed = false

    init(overflowItem: @escaping @Sendable () -> WatchInboxItem, onOverflow: @escaping @Sendable () -> Void) {
        self.overflowItem = overflowItem
        self.onOverflow = onOverflow
    }

    func push(_ item: WatchInboxItem) {
        enum Outcome { case queued, delivered(CheckedContinuation<[WatchInboxItem], Never>), overflowed }
        let outcome: Outcome = lock.withLock {
            guard !closed else { return .queued }
            if let waiter {
                self.waiter = nil
                return .delivered(waiter)
            }
            guard items.count < Self.capacity else {
                items = [overflowItem()]
                closed = true
                return .overflowed
            }
            items.append(item)
            return .queued
        }
        switch outcome {
        case .queued: break
        case let .delivered(waiter): waiter.resume(returning: [item])
        case .overflowed: onOverflow()
        }
    }

    /// Accepts nothing more; the writer still drains what is queued, then `next()` returns an empty batch.
    func finish() {
        let waiter: CheckedContinuation<[WatchInboxItem], Never>? = lock.withLock {
            closed = true
            defer { self.waiter = nil }
            return items.isEmpty ? self.waiter : nil
        }
        waiter?.resume(returning: [])
    }

    /// Everything queued, waiting for the next item when empty; an empty batch means the inbox is finished.
    func next() async -> [WatchInboxItem] {
        await withCheckedContinuation { continuation in
            let ready: [WatchInboxItem]? = lock.withLock {
                if !items.isEmpty {
                    defer { items.removeAll(keepingCapacity: true) }
                    return items
                }
                if closed { return [] }
                waiter = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}

/// One NDJSON line. `message` is the Message on Message events and the explanation on `warning`.
struct WatchFrame: Encodable {
    enum Value: Encodable {
        case text(String)
        case item(MessageItem)

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case let .text(value): try container.encode(value)
            case let .item(value): try container.encode(value)
            }
        }
    }

    let type: WatchEventType
    let timestamp: String
    var conversationId: String?
    var rowId: Int64?
    var message: Value?
    var messageId: String?
    var reaction: MessageReactionItem?
    var unread: Bool?
    var muted: Bool?
    var pinned: Bool?
    var title: String?
    var participants: [MessageParticipant]?
    var code: String?
    var contactsAccess: String?
}

/// Renders frames into NDJSON lines; shared by the subscription callback (Message, Reaction and warning frames)
/// and the writer (`ready` and Conversation frames).
struct WatchFrameRenderer: Sendable {
    let contactResolver: ContactResolver
    let now: @Sendable () -> Date

    func frame(_ type: WatchEventType, _ conversationId: String? = nil) -> WatchFrame {
        WatchFrame(type: type, timestamp: MessagesFormatting.timestampString(now()), conversationId: conversationId)
    }

    /// The line for a Message or Reaction event; `nil` for Conversation events, which the writer renders.
    func line(for event: EngineWatchEvent) -> String? {
        switch event {
        case let .messageUpserted(conversationId, message), let .messageUpdated(conversationId, message):
            var upserted = frame(event.type, conversationId)
            upserted.rowId = message.rowId > 0 ? message.rowId : nil
            let named = names(for: [message.senderHandle] + message.reactions.map(\.participantHandle))
            upserted.message = .item(WatchFrameMapper.messageItem(message, names: named))
            return WatchFrameMapper.encode(upserted)
        case let .messageDeleted(conversationId, messageId):
            var deleted = frame(.messageDeleted, conversationId)
            deleted.messageId = messageId
            return WatchFrameMapper.encode(deleted)
        case let .reactionUpserted(conversationId, messageId, reaction),
             let .reactionDeleted(conversationId, messageId, reaction):
            var reacted = frame(event.type, conversationId)
            reacted.messageId = messageId
            reacted.reaction = WatchFrameMapper.reactionItem(reaction, names: names(for: [reaction.participantHandle]))
            return WatchFrameMapper.encode(reacted)
        case .conversationUpdated, .conversationDeleted:
            return nil
        }
    }

    func warning(_ code: String, _ message: String) -> String? {
        var warning = frame(.warning)
        (warning.code, warning.message) = (code, .text(message))
        return WatchFrameMapper.encode(warning)
    }

    /// Names are resolved on every frame so a Contacts edit shows up on the next line.
    func names(for handles: [String]) -> [String: String] {
        let resolved = (try? contactResolver.resolveHandles(handles)) ?? []
        var names: [String: String] = [:]
        for resolution in resolved {
            names[resolution.rawHandle] = resolution.contact?.displayName
        }
        return names
    }
}

enum WatchFrameMapper {
    /// Watch Messages render exactly like `thread --view full`, with the sender on every Message.
    static func messageItem(_ message: EngineMessageSnapshot, names: [String: String]) -> MessageItem {
        MessagesReadRendering(names: names, view: .full).makeMessage(message, includeSender: true)
    }

    static func reactionItem(_ reaction: EngineReactionSnapshot, names: [String: String]) -> MessageReactionItem {
        MessageReactionItem(
            emoji: MessagesFormatting.emoji(forReactionKey: reaction.reactionKey, isEmoji: reaction.isEmoji),
            sender: MessageParticipant(handle: reaction.participantHandle, name: names[reaction.participantHandle])
        )
    }

    /// One NDJSON line: sorted keys, ISO-8601 dates, and no HTML-style escaping of slashes.
    static func encode(_ frame: WatchFrame) -> String? {
        (try? SmithRenderer.makeEncoder().encode(frame)).flatMap { String(bytes: $0, encoding: .utf8) }
    }
}
