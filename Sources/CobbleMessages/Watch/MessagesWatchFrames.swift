import Foundation
import SmithCore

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

enum WatchInboxItem: Sendable {
    case event(EngineWatchEvent)
    case warning(code: String, message: String)
}

/// One NDJSON line. `replayed` is `true` on a replayed Message and a count on `ready`; `message` is the
/// Message on Message events and the explanation on `warning`.
struct WatchFrame: Encodable {
    enum Value: Encodable {
        case flag(Bool)
        case count(Int)
        case text(String)
        case item(MessageItem)

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case let .flag(value): try container.encode(value)
            case let .count(value): try container.encode(value)
            case let .text(value): try container.encode(value)
            case let .item(value): try container.encode(value)
            }
        }
    }

    let type: WatchEventType
    let timestamp: String
    var conversationId: String?
    var rowId: Int64?
    var replayed: Value?
    var message: Value?
    var messageId: String?
    var reaction: MessageReactionItem?
    var unread: Bool?
    var muted: Bool?
    var pinned: Bool?
    var title: String?
    var participants: [MessageParticipant]?
    var code: String?
    var highWaterRowId: Int64?
    var contactsAccess: String?
}

final class WatchStopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var isStopped: Bool { lock.withLock { stopped } }

    func watch(
        waitUntilCancelled: @escaping @Sendable () async -> Void,
        fatalStream: AsyncStream<String>
    ) -> Task<Bool, Never> {
        Task {
            let failed = await withTaskGroup(of: Bool.self) { group in
                group.addTask { await waitUntilCancelled(); return false }
                group.addTask { for await _ in fatalStream { return true }; return false }
                let result = await group.next() ?? false
                group.cancelAll()
                return result
            }
            self.lock.withLock { self.stopped = true }
            return failed
        }
    }
}

enum WatchFrameMapper {
    static func messageItem(
        _ message: EngineMessageSnapshot, readEngine: any MessagesReadEngine, names: [String: String]
    ) -> MessageItem {
        MessageItem(
            id: message.id, timestamp: MessagesFormatting.timestampString(message.timestamp),
            from: MessageParticipant(handle: message.senderHandle, name: names[message.senderHandle],
                                     isSelf: message.isFromMe),
            text: message.text,
            attachments: message.attachments.map { attachmentItem($0, readEngine: readEngine) },
            reactions: MessagesReadRendering.groupReactions(message.reactions, names: names),
            threadRootId: message.linkedMessageId,
            editedAt: message.editedTimestamp.map(MessagesFormatting.timestampString),
            isDeleted: message.isDeleted
        )
    }

    static func attachmentItem(
        _ attachment: EngineAttachmentSnapshot, readEngine: any MessagesReadEngine
    ) -> MessageAttachmentItem {
        let resolved = try? readEngine.resolveAttachmentPath(attachmentId: attachment.id, srcURL: attachment.srcURL)
        return MessageAttachmentItem(
            id: attachment.id, type: attachment.type, path: resolved?.path, mime: attachment.mimeType,
            fileName: attachment.fileName, fileSize: attachment.fileSize, voiceNote: attachment.isVoiceNote,
            loading: resolved?.path == nil && (resolved?.loading ?? false || attachment.isLoading)
        )
    }

    static func reactionItem(_ reaction: EngineReactionSnapshot, names: [String: String]) -> MessageReactionItem {
        MessageReactionItem(
            emoji: MessagesFormatting.emoji(forReactionKey: reaction.reactionKey, isEmoji: reaction.isEmoji),
            sender: MessageParticipant(handle: reaction.participantHandle, name: names[reaction.participantHandle])
        )
    }

    /// One NDJSON line: sorted keys, ISO-8601 dates, and no HTML-style escaping of slashes.
    static func encode(_ frame: WatchFrame) -> String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(frame)).flatMap { String(data: $0, encoding: .utf8) }
    }
}
