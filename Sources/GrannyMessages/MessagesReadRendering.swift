import Foundation
import GrannyCore

struct MessagesReadRendering {
    let engine: any MessagesReadEngine

    func conversation(
        _ snapshot: EngineConversationSnapshot,
        groups: [[EngineMessageSnapshot]],
        error: ConversationInlineError?,
        attachmentWarnings: inout [String]
    ) -> ConversationReadItem {
        let windowEmpty = groups.isEmpty && error == nil
        var warnings: [String] = []
        let turns = groups.map { makeTurn($0, attachmentWarnings: &warnings) }
        attachmentWarnings += warnings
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
        var participants = snapshot.participants.map { MessageParticipant(handle: $0.handle, isSelf: $0.isSelf) }
        for message in messages {
            participants.append(MessageParticipant(handle: message.senderHandle, isSelf: message.isFromMe))
            participants += message.reactions.map { MessageParticipant(handle: $0.participantHandle) }
        }
        return GrannyDeduplication.deduplicate(participants)
    }

    private func makeTurn(
        _ messages: [EngineMessageSnapshot],
        attachmentWarnings: inout [String]
    ) -> MessageTurn {
        var items: [MessageItem] = []
        for message in messages {
            items.append(makeMessage(message, attachmentWarnings: &attachmentWarnings))
        }
        return MessageTurn(
            sender: messages[0].senderHandle,
            timestamp: MessagesFormatting.timestampString(messages[0].timestamp),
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
        return MessageItem(
            id: message.id,
            timestamp: MessagesFormatting.timestampString(message.timestamp),
            sender: includeSender ? message.senderHandle : nil,
            text: message.text,
            attachments: items,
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
