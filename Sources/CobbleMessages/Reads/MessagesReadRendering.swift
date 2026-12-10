import Foundation
import SmithCore

struct MessagesReadRendering {
    var names: [String: String] = [:]
    var view: OutputView = .summary
    var includeReactions = true

    /// Every Handle a rendered Conversation names, so one Contacts lookup covers the whole page.
    static func handles(_ snapshot: EngineConversationSnapshot, messages: [EngineMessageSnapshot]) -> [String] {
        var handles = snapshot.participants.map(\.handle)
        for message in messages {
            handles.append(message.senderHandle)
            handles += message.reactions.map(\.participantHandle)
        }
        return handles
    }

    static func nonEmptyTitle(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    func conversation(
        _ snapshot: EngineConversationSnapshot,
        groups: [[EngineMessageSnapshot]],
        error: ConversationInlineError?,
        olderCursor: String? = nil
    ) -> ConversationReadItem {
        let turns = groups.map(makeTurn)
        let members = participants(snapshot, messages: groups.flatMap { $0 })
        return ConversationReadItem(
            id: snapshot.id,
            type: snapshot.type,
            title: Self.nonEmptyTitle(snapshot.title),
            label: label(snapshot),
            participantCount: snapshot.participants.isEmpty ? members.count : snapshot.participants.count,
            latestMessageId: turns.last?.messages.last?.id,
            unread: snapshot.isUnread || snapshot.isMarkedUnread,
            unreadCount: snapshot.unreadCount > 0 ? snapshot.unreadCount : nil,
            markedUnread: snapshot.isMarkedUnread,
            participants: view == .full ? members : nil,
            olderCursor: olderCursor,
            turns: turns,
            error: error
        )
    }

    func participants(
        _ snapshot: EngineConversationSnapshot,
        messages: [EngineMessageSnapshot] = []
    ) -> [MessageParticipant] {
        var participants = snapshot.participants.map { participant($0.handle, isSelf: $0.isSelf) }
        for message in messages {
            participants.append(participant(message.senderHandle, isSelf: message.isFromMe))
            if includeReactions { participants += message.reactions.map { participant($0.participantHandle) } }
        }
        return SmithDeduplication.deduplicate(participants)
    }

    func participant(_ handle: String, isSelf: Bool = false) -> MessageParticipant {
        MessageParticipant(handle: handle, name: names[handle], isSelf: isSelf)
    }

    /// Uses the Conversation's participant order for untitled groups.
    func label(_ snapshot: EngineConversationSnapshot) -> String? {
        guard snapshot.type == "group", Self.nonEmptyTitle(snapshot.title) == nil else { return nil }
        let others = snapshot.participants.filter { !$0.isSelf }.map(\.handle)
        let everyone = SmithDeduplication.deduplicate(others, by: \.self)
        guard !everyone.isEmpty else { return nil }
        let shown = everyone.prefix(3).map(display).joined(separator: ", ")
        return everyone.count > 3 ? "\(shown), +\(everyone.count - 3)" : shown
    }

    private func display(_ handle: String) -> String { names[handle] ?? handle }

    private func makeTurn(_ messages: [EngineMessageSnapshot]) -> MessageTurn {
        MessageTurn(
            from: participant(messages[0].senderHandle, isSelf: messages[0].isFromMe),
            messages: messages.map { makeMessage($0) }
        )
    }

    func makeMessage(_ message: EngineMessageSnapshot, includeSender: Bool = false) -> MessageItem {
        let renderedText = message.isRetracted && message.text == "{{sender}} unsent a message" ? nil : message.text
        return MessageItem(
            id: message.id,
            at: MessagesFormatting.timestampString(message.timestamp),
            from: includeSender ? participant(message.senderHandle, isSelf: message.isFromMe) : nil,
            text: renderedText,
            attachments: message.attachments.map(makeAttachment),
            reactions: includeReactions ? Self.groupReactions(message.reactions, names: names) : [],
            links: view == .full ? message.links : [],
            buttons: view == .full ? message.buttons : [],
            threadRootId: message.linkedMessageId,
            editedAt: message.editedTimestamp.map(MessagesFormatting.timestampString),
            isDeleted: message.isRetracted
        )
    }

    private struct ReactionGroupKey: Hashable {
        let isEmoji: Bool
        let emoji: String
    }

    /// Groups identical Reactions by emoji and sticker/emoji kind (first seen first) with each sender's name or Handle.
    static func groupReactions(
        _ reactions: [EngineReactionSnapshot], names: [String: String]
    ) -> [MessageReactionGroup] {
        var order: [ReactionGroupKey] = []
        var senders: [ReactionGroupKey: [String]] = [:]
        for reaction in reactions {
            let emoji = MessagesFormatting.emoji(forReactionKey: reaction.reactionKey, isEmoji: reaction.isEmoji)
            let key = ReactionGroupKey(isEmoji: reaction.isEmoji, emoji: emoji)
            if senders[key] == nil { order.append(key) }
            senders[key, default: []].append(names[reaction.participantHandle] ?? reaction.participantHandle)
        }
        return order.map { key in
            MessageReactionGroup(count: senders[key]?.count ?? 0, emoji: key.emoji, senders: senders[key] ?? [])
        }
    }

    func makeAttachment(_ attachment: EngineAttachmentSnapshot) -> MessageAttachmentItem {
        let fileURL = attachment.srcURL.flatMap(URL.init(string:))
        let localPath = fileURL.flatMap(Self.localAttachmentPath)
        let isReadable = localPath.map { FileManager.default.isReadableFile(atPath: $0) } ?? false
        let item = MessageAttachmentItem(
            id: attachment.id, type: attachment.type, path: isReadable ? localPath : nil,
            mime: attachment.mimeType, fileName: attachment.fileName, fileSize: attachment.fileSize,
            voiceNote: attachment.isVoiceNote, loading: !isReadable && (localPath != nil || attachment.isLoading)
        )
        return view == .full ? item : item.summarized()
    }

    static func localAttachmentPath(_ url: URL) -> String? {
        if url.isFileURL { return url.standardizedFileURL.path }
        guard url.scheme == "asset", let host = url.host, !host.isEmpty, url.query == nil, url.fragment == nil else {
            return nil
        }
        guard let encodedPath = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              let bytes = MessagesFormatting.hexBytes(String(encodedPath.dropFirst())),
              let path = String(validating: bytes, as: UTF8.self), path.hasPrefix("/"), !path.contains("\0")
        else { return nil }
        return path
    }
}
