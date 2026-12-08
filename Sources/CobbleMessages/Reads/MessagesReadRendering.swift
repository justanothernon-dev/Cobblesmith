import Foundation
import SmithCore

struct MessagesReadRendering {
    let engine: any MessagesReadEngine
    var names: [String: String] = [:]
    var view: OutputView = .summary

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
        fallbackLatestMessageId: String? = nil,
        attachmentWarnings: inout [String]
    ) -> ConversationReadItem {
        let windowEmpty = groups.isEmpty && error == nil
        var warnings: [String] = []
        let turns = groups.map { makeTurn($0, attachmentWarnings: &warnings) }
        attachmentWarnings += warnings
        let members = participants(snapshot, messages: groups.flatMap { $0 })
        return ConversationReadItem(
            id: snapshot.id,
            type: snapshot.type,
            title: Self.nonEmptyTitle(snapshot.title),
            label: label(snapshot, speakers: groups.compactMap { $0.last.flatMap(speaker) }),
            participantCount: snapshot.participants.isEmpty ? members.count : snapshot.participants.count,
            latestMessageId: turns.last?.messages.last?.id ?? fallbackLatestMessageId,
            unread: snapshot.isUnread || snapshot.isMarkedUnread,
            unreadCount: snapshot.unreadCount > 0 ? snapshot.unreadCount : nil,
            markedUnread: snapshot.isMarkedUnread,
            reactionOnly: MessagesReadService.isReactionOnly(snapshot),
            automated: MessagesReadService.isAutomated(snapshot),
            windowEmpty: windowEmpty,
            participants: view == .full ? members : nil,
            turns: turns,
            error: error
        )
    }

    func conversation(
        _ snapshot: EngineConversationSnapshot,
        groups: [[EngineMessageSnapshot]],
        error: ConversationInlineError?
    ) -> ConversationReadItem {
        var ignored: [String] = []
        return conversation(snapshot, groups: groups, error: error, attachmentWarnings: &ignored)
    }

    func participants(
        _ snapshot: EngineConversationSnapshot,
        messages: [EngineMessageSnapshot] = []
    ) -> [MessageParticipant] {
        var participants = snapshot.participants.map { participant($0.handle, isSelf: $0.isSelf) }
        for message in messages {
            participants.append(participant(message.senderHandle, isSelf: message.isFromMe))
            participants += message.reactions.map { participant($0.participantHandle) }
        }
        return SmithDeduplication.deduplicate(participants)
    }

    func participant(_ handle: String, isSelf: Bool = false) -> MessageParticipant {
        MessageParticipant(handle: handle, name: names[handle], isSelf: isSelf)
    }

    private func speaker(_ message: EngineMessageSnapshot) -> String? {
        message.isFromMe ? nil : message.senderHandle
    }

    /// Derived only for untitled group Conversations: speakers newest first, then everyone else by name,
    /// up to three names plus a `+N` remainder. A real title is never invented.
    func label(_ snapshot: EngineConversationSnapshot, speakers chronological: [String]) -> String? {
        guard snapshot.type == "group", Self.nonEmptyTitle(snapshot.title) == nil else { return nil }
        let others = snapshot.participants.filter { !$0.isSelf }.map(\.handle)
        var ordered: [String] = []
        for handle in chronological.reversed() where !ordered.contains(handle) { ordered.append(handle) }
        let silent = SmithDeduplication.deduplicate(others, by: \.self).filter { !ordered.contains($0) }
            .sorted { display($0) < display($1) }
        let everyone = ordered + silent
        guard !everyone.isEmpty else { return nil }
        let shown = everyone.prefix(3).map(display).joined(separator: ", ")
        return everyone.count > 3 ? "\(shown), +\(everyone.count - 3)" : shown
    }

    private func display(_ handle: String) -> String { names[handle] ?? handle }

    private func makeTurn(
        _ messages: [EngineMessageSnapshot],
        attachmentWarnings: inout [String]
    ) -> MessageTurn {
        var items: [MessageItem] = []
        for message in messages {
            items.append(makeMessage(message, attachmentWarnings: &attachmentWarnings))
        }
        return MessageTurn(
            from: participant(messages[0].senderHandle, isSelf: messages[0].isFromMe),
            messages: items
        )
    }

    func makeMessage(
        _ message: EngineMessageSnapshot,
        includeSender: Bool = false,
        attachmentWarnings: inout [String]
    ) -> MessageItem {
        var items: [MessageAttachmentItem] = []
        for attachment in message.attachments {
            items.append(makeAttachment(attachment, warnings: &attachmentWarnings))
        }
        let renderedText = message.isRetracted && message.text == "{{sender}} unsent a message" ? nil : message.text
        return MessageItem(
            id: message.id,
            timestamp: MessagesFormatting.timestampString(message.timestamp),
            from: includeSender ? participant(message.senderHandle, isSelf: message.isFromMe) : nil,
            text: renderedText,
            attachments: items,
            reactions: Self.groupReactions(message.reactions, names: names),
            threadRootId: message.linkedMessageId,
            editedAt: message.editedTimestamp.map(MessagesFormatting.timestampString),
            isDeleted: message.isRetracted
        )
    }

    /// Groups identical Reactions by emoji (first seen first) with each sender's resolved name or Handle.
    static func groupReactions(
        _ reactions: [EngineReactionSnapshot], names: [String: String]
    ) -> [MessageReactionGroup] {
        var order: [String] = []
        var senders: [String: [String]] = [:]
        for reaction in reactions {
            let emoji = MessagesFormatting.emoji(forReactionKey: reaction.reactionKey, isEmoji: reaction.isEmoji)
            if senders[emoji] == nil { order.append(emoji) }
            senders[emoji, default: []].append(names[reaction.participantHandle] ?? reaction.participantHandle)
        }
        return order.map { MessageReactionGroup(count: senders[$0]?.count ?? 0, emoji: $0, senders: senders[$0] ?? []) }
    }

    func makeMessage(_ message: EngineMessageSnapshot, includeSender: Bool = false) -> MessageItem {
        var ignored: [String] = []
        return makeMessage(message, includeSender: includeSender, attachmentWarnings: &ignored)
    }

    private func makeAttachment(
        _ attachment: EngineAttachmentSnapshot,
        warnings: inout [String]
    ) -> MessageAttachmentItem {
        let resolution: AttachmentPathResolution
        do {
            resolution = try engine.resolveAttachmentPath(attachmentId: attachment.id, srcURL: attachment.srcURL)
        } catch {
            warnings.append("Attachment \(attachment.id) path lookup failed: \(error.localizedDescription)")
            resolution = AttachmentPathResolution(path: nil, loading: attachment.isLoading)
        }
        let item = MessageAttachmentItem(
            id: attachment.id,
            type: attachment.type,
            path: resolution.path,
            mime: attachment.mimeType,
            fileName: attachment.fileName,
            fileSize: attachment.fileSize,
            voiceNote: attachment.isVoiceNote,
            loading: resolution.path == nil && (resolution.loading || attachment.isLoading)
        )
        return view == .full ? item : item.summarized()
    }
}
