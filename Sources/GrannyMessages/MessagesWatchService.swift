import Foundation
import GrannyCore

/// Stateless passive NDJSON event watcher for `granny messages watch`: nothing is stored on disk and no
/// read or unread state is touched, so a consumer resumes with `--after-rowid` from its own last `rowId`.
public struct MessagesWatchService: Sendable {
    fileprivate let watchEngine: any MessagesWatchEngine
    fileprivate let watchStore: any MessagesWatchStore
    fileprivate let readEngine: any MessagesReadEngine
    fileprivate let contactResolver: ContactResolver
    fileprivate let now: @Sendable () -> Date

    public init(
        watchEngine: any MessagesWatchEngine,
        watchStore: any MessagesWatchStore,
        readEngine: any MessagesReadEngine,
        contactResolver: ContactResolver = ContactResolver(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.watchEngine = watchEngine
        self.watchStore = watchStore
        self.readEngine = readEngine
        self.contactResolver = contactResolver
        self.now = now
    }

    public func run(
        _ options: MessagesWatchOptions = MessagesWatchOptions(),
        emit: @escaping @Sendable (String) -> Void,
        waitUntilCancelled: @escaping @Sendable () async -> Void
    ) async throws -> GrannyExitCode {
        guard options.debounceMilliseconds >= 0 else {
            throw GrannyError(code: "usage_error", message: "--debounce-ms must be 0 or more.", exitCode: .usageError)
        }
        // Subscribing first lets the stream buffer everything that lands while replay and `ready` are prepared.
        let (events, inbox) = AsyncStream.makeStream(of: EngineWatchEvent.self)
        let stop = try await watchEngine.startWatching { inbox.yield($0) }
        do {
            let chats = try await chatFilter(options.chatTargets)
            let session = WatchSession(service: self, options: options, chatFilter: chats, emit: emit)
            try await session.replayAndAnnounceReady()
            let pump = Task {
                for await event in events {
                    await session.handle(event)
                }
                await session.flushPending()
            }
            await waitUntilCancelled()
            // Stop the source, then let the pump drain what was already delivered before returning.
            await stop()
            inbox.finish()
            await pump.value
            return .success
        } catch {
            inbox.finish()
            await stop()
            throw error
        }
    }

    /// Resolves `--chat` targets (Conversation GUID, Handle, or Contact name) to Conversation IDs.
    private func chatFilter(_ targets: [String]) async throws -> Set<String>? {
        guard !targets.isEmpty else { return nil }
        let conversations = try await readEngine.listConversations()
        let handles = conversations.flatMap { $0.participants.filter { !$0.isSelf }.map(\.handle) }
        var normalized: [String: String] = [:]
        for resolution in try contactResolver.resolveHandles(handles) {
            normalized[resolution.rawHandle] = resolution.normalizedHandle
        }
        var ids = Set<String>()
        for raw in targets {
            let target = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if conversations.contains(where: { $0.id == target }) {
                ids.insert(target)
                continue
            }
            let wanted = Set(try contactResolver.resolveHandles(try targetHandles(target)).map(\.normalizedHandle))
            let matches = conversations.filter { conversation in
                conversation.participants.contains { !$0.isSelf && wanted.contains(normalized[$0.handle] ?? "") }
            }
            let direct = matches.filter { $0.type != "group" }
            guard !matches.isEmpty else {
                let message = "No Conversation matched --chat \"\(target)\"."
                throw GrannyError(code: "conversation_not_found", message: message, exitCode: .notFound)
            }
            ids.formUnion((direct.isEmpty ? matches : direct).map(\.id))
        }
        return ids
    }

    private func targetHandles(_ target: String) throws -> [String] {
        guard !target.contains(";") else { return [] }
        if target.contains("@") || target.rangeOfCharacter(from: .letters) == nil {
            return [target]
        }
        let card = try contactResolver.resolveByName(target)
        return card.phoneHandles + card.emailHandles
    }
}

extension MessagesWatchOptions {
    /// Parses repeatable or comma-separated `--events` values; nil (no values) means every event type.
    public static func parseEventTypes(_ raw: [String]) throws -> Set<WatchEventType>? {
        let names = raw.flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
        guard !names.isEmpty else { return nil }
        return Set(try names.map { name in
            guard let type = WatchEventType(rawValue: name) else {
                throw GrannyError(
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

/// One NDJSON line. `replayed` is `true` on a replayed Message and a count on `ready`; `message` is the
/// Message on Message events and the explanation on `warning`.
private struct WatchFrame: Encodable {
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

/// Owns one run's in-memory state and serializes every emitted line.
private actor WatchSession {
    private let service: MessagesWatchService
    private let options: MessagesWatchOptions
    private let chatFilter: Set<String>?
    private let emit: @Sendable (String) -> Void
    private var replayedIds = Set<String>()
    private var replayedRowIds = Set<Int64>()
    private var pending: [WatchFrame] = []
    private var members: [String: [MessageParticipant]] = [:]

    init(
        service: MessagesWatchService,
        options: MessagesWatchOptions,
        chatFilter: Set<String>?,
        emit: @escaping @Sendable (String) -> Void
    ) {
        self.service = service
        self.options = options
        self.chatFilter = chatFilter
        self.emit = emit
    }

    /// Replays rows after `--after-rowid` in ascending `ROWID` order, then emits `ready`.
    func replayAndAnnounceReady() async throws {
        var highWater = try service.watchStore.currentMaxMessageRowId()
        if let afterRowId = options.afterRowId, afterRowId > highWater {
            warn("rowid_reset", "--after-rowid \(afterRowId) is past the newest Messages ROWID \(highWater): the "
                + "database was restored or reset, so nothing was replayed. Resume from highWaterRowId.")
        } else if let afterRowId = options.afterRowId {
            let rows = try service.watchStore.rowsAfter(rowId: afterRowId, conversationGuids: chatFilter)
            for row in rows where !replayedRowIds.contains(row.rowId) {
                highWater = max(highWater, row.rowId)
                await replay(row)
            }
        }
        let probe = try? service.contactResolver.resolveHandles(["contacts-access-probe"]).first
        let access = probe?.contactsAccess ?? .denied
        if access != .granted {
            warn("contacts_degraded", "Contacts access is \(access.rawValue): participants carry Handles without "
                + "names and --chat cannot match Contact names. Run granny authorize to grant it.")
        }
        var ready = frame(.ready)
        (ready.highWaterRowId, ready.contactsAccess) = (highWater, access.rawValue)
        ready.replayed = .count(replayedIds.count)
        write(ready)
    }

    private func replay(_ row: ReplayRowSnapshot) async {
        guard wants(.messageUpserted) else { return }
        let (engine, chat, guid) = (service.watchEngine, row.conversationId, row.messageGuid)
        guard let hydrated = try? await engine.hydrateMessage(conversationId: chat, messageGuid: guid) else {
            warn("replay_unreadable", "Message \(row.messageGuid) (ROWID \(row.rowId)) could not be read for replay.")
            return
        }
        // Buffered or later live arrivals of this Message are duplicates of the replayed frame.
        replayedIds.insert(row.messageGuid)
        replayedRowIds.insert(row.rowId)
        await emitMessage(.messageUpserted, in: row.conversationId, hydrated, rowId: row.rowId, replayed: true)
    }

    func handle(_ event: EngineWatchEvent) async {
        switch event {
        case let .messageUpserted(conversationId, message):
            guard !replayedIds.contains(message.id), !replayedRowIds.contains(message.rowId) else { return }
            await emitMessage(.messageUpserted, in: conversationId, message, rowId: message.rowId)
        case let .messageUpdated(conversationId, message):
            await emitMessage(.messageUpdated, in: conversationId, message, rowId: message.rowId)
        case let .messageDeleted(conversationId, messageId):
            emitPlain(.messageDeleted, in: conversationId, messageId: messageId)
        case let .reactionUpserted(conversationId, messageId, reaction):
            await emitReaction(.reactionUpserted, in: conversationId, messageId: messageId, reaction)
        case let .reactionDeleted(conversationId, messageId, reaction):
            await emitReaction(.reactionDeleted, in: conversationId, messageId: messageId, reaction)
        case let .conversationUpdated(conversationId, unread, muted, pinned, title):
            members[conversationId] = nil
            var patch = frame(.conversationUpdated, conversationId)
            (patch.unread, patch.muted, patch.pinned, patch.title) = (unread, muted, pinned, title)
            await debounce(patch)
        case let .conversationDeleted(conversationId):
            await flush(conversationId)
            members[conversationId] = nil
            emitPlain(.conversationDeleted, in: conversationId)
        }
    }

    /// Emits every `conversation.updated` patch still waiting out its debounce window.
    func flushPending() async {
        for conversationId in pending.compactMap(\.conversationId) {
            await flush(conversationId)
        }
    }

    /// Only `conversation.updated` patches wait: repeats for one Conversation inside the window merge into one
    /// frame sent when the window (opened by the first patch) closes. Messages and reactions never wait.
    private func debounce(_ patch: WatchFrame) async {
        guard let conversationId = patch.conversationId, passes(patch.type, conversationId) else { return }
        if let index = pending.firstIndex(where: { $0.conversationId == conversationId }) {
            pending[index].unread = patch.unread ?? pending[index].unread
            pending[index].muted = patch.muted ?? pending[index].muted
            pending[index].pinned = patch.pinned ?? pending[index].pinned
            pending[index].title = patch.title ?? pending[index].title
            return
        }
        pending.append(patch)
        let window = options.debounceMilliseconds
        guard window > 0 else { return await flush(conversationId) }
        Task {
            try? await Task.sleep(for: .milliseconds(window))
            await self.flush(conversationId)
        }
    }

    private func flush(_ conversationId: String) async {
        guard let index = pending.firstIndex(where: { $0.conversationId == conversationId }) else { return }
        var updated = pending.remove(at: index)
        updated.participants = await participants(conversationId)
        write(updated)
    }

    private func emitMessage(
        _ type: WatchEventType,
        in conversationId: String,
        _ message: EngineMessageSnapshot,
        rowId: Int64,
        replayed: Bool = false
    ) async {
        guard passes(type, conversationId) else { return }
        var upserted = frame(type, conversationId)
        (upserted.rowId, upserted.replayed) = (rowId > 0 ? rowId : nil, replayed ? .flag(true) : nil)
        upserted.message = .item(item(message))
        let extra = [MessageParticipant(handle: message.senderHandle, isSelf: message.isFromMe)]
            + message.reactions.map { MessageParticipant(handle: $0.participantHandle) }
        upserted.participants = await participants(conversationId, including: extra)
        write(upserted)
    }

    private func emitPlain(_ type: WatchEventType, in conversationId: String, messageId: String? = nil) {
        guard passes(type, conversationId) else { return }
        var plain = frame(type, conversationId)
        plain.messageId = messageId
        write(plain)
    }

    private func emitReaction(
        _ type: WatchEventType,
        in conversationId: String,
        messageId: String,
        _ reaction: EngineReactionSnapshot
    ) async {
        guard passes(type, conversationId) else { return }
        var reacted = frame(type, conversationId)
        reacted.messageId = messageId
        reacted.reaction = reactionItem(reaction)
        let sender = [MessageParticipant(handle: reaction.participantHandle)]
        reacted.participants = await participants(conversationId, including: sender)
        write(reacted)
    }

    /// Conversation members are cached until the Conversation changes; names are resolved on every event so
    /// a Contacts edit shows up on the next line.
    private func participants(
        _ conversationId: String,
        including extra: [MessageParticipant] = []
    ) async -> [MessageParticipant] {
        if members[conversationId] == nil {
            let seen = try? await service.watchEngine.conversationSnapshot(conversationId: conversationId)?.participants
            members[conversationId] = seen?.map { MessageParticipant(handle: $0.handle, isSelf: $0.isSelf) }
        }
        let everyone = GrannyDeduplication.deduplicate((members[conversationId] ?? []) + extra)
        let resolved = (try? service.contactResolver.resolveHandles(everyone.map(\.handle))) ?? []
        var names: [String: String] = [:]
        for resolution in resolved {
            names[resolution.rawHandle] = resolution.contact?.displayName
        }
        return everyone.map { MessageParticipant(handle: $0.handle, name: names[$0.handle], isSelf: $0.isSelf) }
    }

    private func item(_ message: EngineMessageSnapshot) -> MessageItem {
        MessageItem(
            id: message.id,
            timestamp: MessagesFormatting.timestampString(message.timestamp),
            sender: message.senderHandle,
            text: message.text,
            attachments: message.attachments.map(attachmentItem),
            reactions: message.reactions.map(reactionItem),
            threadRootId: message.linkedMessageId,
            editedAt: message.editedTimestamp.map(MessagesFormatting.timestampString),
            isDeleted: message.isDeleted
        )
    }

    private func attachmentItem(_ attachment: EngineAttachmentSnapshot) -> MessageAttachmentItem {
        let engine = service.readEngine
        let resolved = try? engine.resolveAttachmentPath(attachmentId: attachment.id, srcURL: attachment.srcURL)
        return MessageAttachmentItem(
            id: attachment.id,
            type: attachment.type,
            path: resolved?.path,
            mime: attachment.mimeType,
            fileName: attachment.fileName,
            fileSize: attachment.fileSize,
            voiceNote: attachment.isVoiceNote,
            loading: resolved?.path == nil && (resolved?.loading ?? false || attachment.isLoading)
        )
    }

    private func reactionItem(_ reaction: EngineReactionSnapshot) -> MessageReactionItem {
        MessageReactionItem(
            emoji: MessagesFormatting.emoji(forReactionKey: reaction.reactionKey, isEmoji: reaction.isEmoji),
            sender: reaction.participantHandle
        )
    }

    private func warn(_ code: String, _ message: String) {
        var warning = frame(.warning)
        (warning.code, warning.message) = (code, .text(message))
        write(warning)
    }

    private func frame(_ type: WatchEventType, _ conversationId: String? = nil) -> WatchFrame {
        let stamp = MessagesFormatting.timestampString(service.now())
        return WatchFrame(type: type, timestamp: stamp, conversationId: conversationId)
    }

    /// `ready` and `warning` describe the stream itself, so `--events` never filters them out.
    private func wants(_ type: WatchEventType) -> Bool {
        type == .ready || type == .warning || options.eventTypes?.contains(type) ?? true
    }

    private func passes(_ type: WatchEventType, _ conversationId: String) -> Bool {
        wants(type) && chatFilter?.contains(conversationId) ?? true
    }

    /// Callers check `passes` first; a `false` patch value is kept because it is the news.
    private func write(_ frame: WatchFrame) {
        if let line = try? GrannyJSON.encodeToString(frame, preservingFalseFor: ["unread", "muted", "pinned"]) {
            emit(line)
        }
    }
}
