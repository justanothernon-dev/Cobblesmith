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
        let (events, inbox) = AsyncStream.makeStream(of: WatchInboxItem.self)
        let (fatalStream, fatalContinuation) = AsyncStream.makeStream(of: String.self)
        let stop: @Sendable () async -> Void
        if let extended = watchEngine as? any MessagesWatchExtendedEngine {
            stop = try await extended.startWatching(
                onEvent: { inbox.yield(.event($0)) },
                onWarning: { code, message in inbox.yield(.warning(code: code, message: message)) },
                onFatalError: { message in
                    inbox.yield(.warning(code: "watcher_died", message: message))
                    fatalContinuation.yield(message)
                    fatalContinuation.finish()
                }
            )
        } else {
            stop = try await watchEngine.startWatching { inbox.yield(.event($0)) }
        }
        let stopFlag = WatchStopFlag()
        let stopTask = stopFlag.watch(waitUntilCancelled: waitUntilCancelled, fatalStream: fatalStream)
        do {
            let chats = try await chatFilter(options.chatTargets)
            let session = WatchSession(service: self, options: options, chatFilter: chats, emit: emit)
            let completed = try await session.replayAndAnnounceReady(shouldStop: { stopFlag.isStopped })
            let pump: Task<Void, Never>? = completed ? Task {
                for await item in events {
                    switch item {
                    case let .event(event): await session.handle(event)
                    case let .warning(code, message): await session.emitWarning(code, message)
                    }
                }
                await session.flushPending()
            } : nil
            let failed = await stopTask.value
            fatalContinuation.finish()
            await stop()
            inbox.finish()
            await pump?.value
            return failed ? .runtimeOrUncertainFailure : .success
        } catch {
            stopTask.cancel()
            fatalContinuation.finish()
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

    func emitWarning(_ code: String, _ message: String) {
        warn(code, message)
    }

    /// Replays rows after `--after-rowid` in ascending `ROWID` order, then emits `ready`.
    /// Never advances `ready.highWaterRowId` past a row whose replay hydration failed.
    func replayAndAnnounceReady(shouldStop: @Sendable () -> Bool = { false }) async throws -> Bool {
        if shouldStop() { return false }
        let currentMax = try service.watchStore.currentMaxMessageRowId()
        var highWater = currentMax
        if let afterRowId = options.afterRowId, afterRowId > currentMax {
            warn("rowid_reset", "--after-rowid \(afterRowId) is past the newest Messages ROWID \(currentMax): the "
                + "database was restored or reset, so nothing was replayed. Resume from highWaterRowId.")
        } else if let afterRowId = options.afterRowId {
            let rows = try service.watchStore.rowsAfter(rowId: afterRowId, conversationGuids: chatFilter)
            var checkpoint = afterRowId
            var firstFailureRowId: Int64?
            for row in rows where !replayedRowIds.contains(row.rowId) {
                if shouldStop() { return false }
                let succeeded = await replay(row)
                if succeeded, firstFailureRowId == nil {
                    checkpoint = max(checkpoint, row.rowId)
                } else if !succeeded, firstFailureRowId == nil {
                    firstFailureRowId = row.rowId
                }
            }
            highWater = firstFailureRowId == nil ? max(currentMax, checkpoint) : checkpoint
        }
        if shouldStop() { return false }
        let probe = try? service.contactResolver.resolveHandles(["contacts-access-probe"]).first
        let access = probe?.contactsAccess ?? .denied
        if access != .granted {
            warn("contacts_degraded", "Contacts access is \(access.rawValue): participants carry Handles without "
                + "names and --chat cannot match Contact names. Run granny authorize to grant it.")
        }
        var ready = frame(.ready)
        (ready.highWaterRowId, ready.contactsAccess) = (highWater, access.rawValue)
        ready.replayed = .count(replayedRowIds.count)
        write(ready)
        return true
    }

    private func replay(_ row: ReplayRowSnapshot) async -> Bool {
        guard wants(.messageUpserted) else { return true }
        let (engine, chat, guid) = (service.watchEngine, row.conversationId, row.messageGuid)
        let hydratedParts: [EngineMessageSnapshot]
        do {
            if let extended = engine as? any MessagesWatchExtendedEngine {
                hydratedParts = try await extended.hydrateMultipartMessages(conversationId: chat, messageGuid: guid)
            } else if let single = try await engine.hydrateMessage(conversationId: chat, messageGuid: guid) {
                hydratedParts = [single]
            } else {
                hydratedParts = []
            }
        } catch {
            warn("replay_unreadable", "Message \(row.messageGuid) (ROWID \(row.rowId)) could not be read for replay.")
            return false
        }
        guard !hydratedParts.isEmpty else {
            warn("replay_unreadable", "Message \(row.messageGuid) (ROWID \(row.rowId)) could not be read for replay.")
            return false
        }
        replayedIds.insert(row.messageGuid)
        replayedRowIds.insert(row.rowId)
        for part in hydratedParts {
            replayedIds.insert(part.id)
            if part.isDeleted || (part.isAction && part.text == "{{sender}} unsent a message") {
                if wants(.messageDeleted) {
                    var deleted = frame(.messageDeleted, row.conversationId)
                    (deleted.messageId, deleted.rowId, deleted.replayed) = (part.id, row.rowId, .flag(true))
                    write(deleted)
                }
            } else {
                await emitMessage(.messageUpserted, in: row.conversationId, part, rowId: row.rowId, replayed: true)
            }
        }
        return true
    }

    func handle(_ event: EngineWatchEvent) async {
        switch event {
        case let .messageUpserted(conversationId, message):
            // Deduplicate by exact part ID so a live multipart sibling is never suppressed by another replayed part.
            guard !replayedIds.contains(message.id) else { return }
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
            id: message.id, timestamp: MessagesFormatting.timestampString(message.timestamp),
            sender: message.senderHandle, text: message.text,
            attachments: message.attachments.map(attachmentItem),
            reactions: message.reactions.map(reactionItem),
            threadRootId: message.linkedMessageId,
            editedAt: message.editedTimestamp.map(MessagesFormatting.timestampString),
            isDeleted: message.isDeleted
        )
    }

    private func attachmentItem(_ attachment: EngineAttachmentSnapshot) -> MessageAttachmentItem {
        let resolved = try? service.readEngine.resolveAttachmentPath(attachmentId: attachment.id,
                                                                     srcURL: attachment.srcURL)
        return MessageAttachmentItem(
            id: attachment.id, type: attachment.type, path: resolved?.path, mime: attachment.mimeType,
            fileName: attachment.fileName, fileSize: attachment.fileSize, voiceNote: attachment.isVoiceNote,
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

    private func wants(_ type: WatchEventType) -> Bool {
        type == .ready || type == .warning || options.eventTypes?.contains(type) ?? true
    }

    private func passes(_ type: WatchEventType, _ conversationId: String) -> Bool {
        wants(type) && chatFilter?.contains(conversationId) ?? true
    }

    private func write(_ frame: WatchFrame) {
        let keep: Set<String> = ["unread", "muted", "pinned"]
        if let line = try? GrannyJSON.encodeToString(frame, preservingFalseFor: keep) { emit(line) }
    }
}
