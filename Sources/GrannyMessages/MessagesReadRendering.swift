import Foundation
import GrannyCore

struct MessagesReadRendering {
    let engine: any MessagesReadEngine

    func conversation(
        _ snapshot: EngineConversationSnapshot,
        groups: [[EngineMessageSnapshot]],
        error: ConversationInlineError?
    ) -> ConversationReadItem {
        let windowEmpty = groups.isEmpty && error == nil
        return ConversationReadItem(
            id: snapshot.id,
            type: snapshot.type,
            title: snapshot.title,
            unread: snapshot.isUnread || snapshot.isMarkedUnread,
            unreadCount: snapshot.unreadCount > 0 ? snapshot.unreadCount : nil,
            markedUnread: snapshot.isMarkedUnread,
            reactionOnly: MessagesReadService.isReactionOnly(snapshot),
            automated: MessagesReadService.isAutomated(snapshot),
            windowEmpty: windowEmpty,
            participants: participants(snapshot, messages: groups.flatMap { $0 }),
            turns: groups.map(makeTurn),
            error: error
        )
    }

    func participants(
        _ snapshot: EngineConversationSnapshot,
        messages: [EngineMessageSnapshot] = []
    ) -> [MessageParticipant] {
        var participants = snapshot.participants.map { MessageParticipant(handle: $0.handle, isSelf: $0.isSelf) }
        for message in messages {
            participants.append(MessageParticipant(handle: message.senderHandle, isSelf: message.isFromMe))
            participants += message.reactions.map { MessageParticipant(handle: $0.participantHandle) }
        }
        return GrannyDeduplication.deduplicate(participants)
    }

    private func makeTurn(_ messages: [EngineMessageSnapshot]) -> MessageTurn {
        MessageTurn(
            sender: messages[0].senderHandle,
            timestamp: MessagesFormatting.timestampString(messages[0].timestamp),
            messages: messages.map { makeMessage($0) }
        )
    }

    func makeMessage(_ message: EngineMessageSnapshot, includeSender: Bool = false) -> MessageItem {
        MessageItem(
            id: message.id,
            timestamp: MessagesFormatting.timestampString(message.timestamp),
            sender: includeSender ? message.senderHandle : nil,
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
