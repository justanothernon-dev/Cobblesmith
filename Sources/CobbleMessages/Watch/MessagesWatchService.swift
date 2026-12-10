import Foundation
import SmithCore
import SmithIdentity

/// Stateless, live-only, passive NDJSON event watcher for `cobble messages watch`: nothing is stored on disk,
/// no read or unread state is touched, and nothing from before `ready` is replayed.
public struct MessagesWatchService: Sendable {
    fileprivate let watchEngine: any MessagesWatchEngine
    fileprivate let readEngine: any MessagesReadEngine
    fileprivate let contactResolver: ContactResolver
    fileprivate let now: @Sendable () -> Date

    init(
        watchEngine: any MessagesWatchEngine,
        readEngine: any MessagesReadEngine,
        contactResolver: ContactResolver = ContactResolver(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.watchEngine = watchEngine
        self.readEngine = readEngine
        self.contactResolver = contactResolver
        self.now = now
    }

    /// Resolves `--chat` first, subscribes, emits `ready`, then streams until `waitUntilCancelled` returns
    /// (exit 0), the watcher dies, or this subscriber's inbox overflows (both exit 5 after their warning line).
    public func run(
        _ options: MessagesWatchOptions = MessagesWatchOptions(),
        emit: @escaping @Sendable (String) -> Void,
        waitUntilCancelled: @escaping @Sendable () async -> Void
    ) async throws -> SmithExitCode {
        guard options.debounceMilliseconds >= 0 else {
            throw SmithError(code: "usage_error", message: "--debounce-ms must be 0 or more.", exitCode: .usageError)
        }
        let filter = WatchFilter(eventTypes: options.eventTypes, chats: try await chatFilter(options.chatTargets))
        let renderer = WatchFrameRenderer(contactResolver: contactResolver, now: now)
        let (failure, failed) = AsyncStream.makeStream(of: Void.self)
        let inbox = WatchInbox(
            overflowItem: { .overflow(renderer.warning(WatchInbox.overflowCode, WatchInbox.overflowMessage) ?? "") },
            onOverflow: { failed.yield(); failed.finish() }
        )
        let warn: @Sendable (String, String) -> Void = { code, message in
            if let line = renderer.warning(code, message) { inbox.push(.line(line)) }
        }
        let stop = try await watchEngine.startWatching(
            onEvent: { event in
                guard filter.admits(event) else { return }
                if let line = renderer.line(for: event) {
                    inbox.push(.line(line))
                } else {
                    inbox.push(.conversation(event))
                }
            },
            onWarning: warn,
            onFatalError: { message in
                warn("watcher_died", message)
                failed.yield(); failed.finish()
            }
        )
        let engine = watchEngine
        let session = WatchSession(options: options, filter: filter, renderer: renderer, emit: emit) {
            try await engine.conversationSnapshot(conversationId: $0)
        }
        await session.announceReady()
        let pump = Task {
            while case let batch = await inbox.next(), !batch.isEmpty {
                for item in batch { await session.receive(item) }
            }
            await session.drain()
        }
        let endTask = Task { await Self.waitForEnd(waitUntilCancelled, failure: failure) }
        let didFail = await withTaskCancellationHandler { await endTask.value } onCancel: { endTask.cancel() }
        failed.finish()
        await stop()
        inbox.finish()
        await pump.value
        return didFail ? .runtimeOrUncertainFailure : .success
    }

    /// `true` when the watcher died or the inbox overflowed, `false` when the caller ended the watch.
    private static func waitForEnd(
        _ waitUntilCancelled: @escaping @Sendable () async -> Void,
        failure: AsyncStream<Void>
    ) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { await waitUntilCancelled(); return false }
            group.addTask { for await _ in failure { return true }; return false }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }

    /// Resolves every `--chat` target (Conversation ID, group title, Handle, or Contact name) before subscribing.
    /// Unlike single-target commands, a target may match several Conversations; all of them are watched.
    private func chatFilter(_ targets: [String]) async throws -> Set<String>? {
        guard !targets.isEmpty else { return nil }
        var ids = Set<String>()
        for raw in targets {
            let target = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = try await chatMatches(target)
            guard !matches.isEmpty else {
                let message = "No Conversation matched --chat \"\(target)\"."
                throw SmithError(code: "conversation_not_found", message: message, exitCode: .notFound)
            }
            ids.formUnion(matches)
        }
        return ids
    }

    private func chatMatches(_ target: String) async throws -> Set<String> {
        guard !target.isEmpty else { return [] }
        if MessagesTargetMatching.isConversationID(target) {
            return try await readEngine.lookupConversation(target).map { [$0.id] } ?? []
        }
        let isHandle = HandleKeys.looksLikeHandle(target)
        let titled = isHandle ? [] : try await readEngine.conversationIDs(matchingTitle: target)
        let handles: [String]
        if isHandle {
            handles = [target]
        } else {
            do {
                let card = try contactResolver.resolveByName(target)
                handles = card.phoneHandles + card.emailHandles
            } catch let error as SmithError where error.exitCode == .notFound && !titled.isEmpty {
                handles = []
            }
        }
        let wanted = Set(handles.map(contactResolver.normalizeHandle))
        guard !wanted.isEmpty else { return titled }
        let matches = try await readEngine.conversations(matchingHandles: wanted).filter { conversation in
            conversation.participants.contains {
                !$0.isSelf && wanted.contains(contactResolver.normalizeHandle($0.handle))
            }
        }
        let direct = matches.filter { $0.type != "group" }
        return titled.union((direct.isEmpty ? matches : direct).map(\.id))
    }
}

/// Owns one run's in-memory state and serializes every emitted line.
private actor WatchSession {
    private let options: MessagesWatchOptions
    private let filter: WatchFilter
    private let renderer: WatchFrameRenderer
    private let emit: @Sendable (String) -> Void
    private let snapshot: @Sendable (String) async throws -> EngineConversationSnapshot?
    private var members: [String: [MessageParticipant]] = [:]
    /// Debounced `conversation.updated` frames waiting out their window, keyed by Conversation ID.
    private var pending: [String: WatchFrame] = [:]
    /// Bumped when a window opens, emits, or is cancelled, so a flush that slept or awaited participants emits
    /// only if its window is still the current one.
    private var generations: [String: UInt64] = [:]
    private var deleted = Set<String>()
    private var flushTasks: [String: Task<Void, Never>] = [:]

    init(
        options: MessagesWatchOptions,
        filter: WatchFilter,
        renderer: WatchFrameRenderer,
        emit: @escaping @Sendable (String) -> Void,
        snapshot: @escaping @Sendable (String) async throws -> EngineConversationSnapshot?
    ) {
        self.options = options
        self.filter = filter
        self.renderer = renderer
        self.emit = emit
        self.snapshot = snapshot
    }

    /// `ready` is always the first line.
    func announceReady() {
        let access = renderer.contactResolver.authorizationStatus()
        var ready = frame(.ready)
        ready.contactsAccess = access.rawValue
        write(ready)
        if access != .granted {
            warn("contacts_degraded", "Contacts access is \(access.rawValue): participants carry Handles without "
                + "names and --chat cannot match Contact names. Run cobble authorize to grant it.")
        }
    }

    func receive(_ item: WatchInboxItem) async {
        switch item {
        case let .line(line): emit(line)
        case let .conversation(event): await handle(event)
        case let .overflow(line):
            cancelPendingUpdates()
            if !line.isEmpty { emit(line) }
        }
    }

    private func cancelPendingUpdates() {
        for conversationId in Set(flushTasks.keys).union(pending.keys) {
            generations[conversationId] = (generations[conversationId] ?? 0) &+ 1
            flushTasks.removeValue(forKey: conversationId)?.cancel()
            pending.removeValue(forKey: conversationId)
        }
    }

    private func handle(_ event: EngineWatchEvent) async {
        switch event {
        case let .conversationUpdated(conversationId, unread, muted, pinned, title):
            members[conversationId] = nil
            var patch = frame(.conversationUpdated, conversationId)
            (patch.unread, patch.muted, patch.pinned, patch.title) = (
                unread, muted, pinned, MessagesReadRendering.nonEmptyTitle(title)
            )
            await debounce(patch, conversationId)
        case let .conversationDeleted(conversationId):
            await settle(conversationId)
            generations[conversationId] = (generations[conversationId] ?? 0) &+ 1
            deleted.insert(conversationId)
            members[conversationId] = nil
            if filter.wants(.conversationDeleted) { write(frame(.conversationDeleted, conversationId)) }
        default:
            return
        }
    }

    /// At shutdown, settles every open window so no flush outlives the run.
    func drain() async {
        for conversationId in Set(flushTasks.keys).union(pending.keys).sorted() {
            await settle(conversationId)
        }
    }

    /// Ends a Conversation's window now: stops its sleeping flush, waits out a flush already past its sleep,
    /// then emits whatever is still pending, so nothing for it can emit after this returns.
    private func settle(_ conversationId: String) async {
        if let task = flushTasks.removeValue(forKey: conversationId) {
            task.cancel()
            await task.value
        }
        if pending[conversationId] != nil, let generation = generations[conversationId] {
            await flush(conversationId, generation)
        }
    }

    /// Only `conversation.updated` patches wait: repeats for one Conversation inside the window merge into one
    /// frame sent when the window (opened by the first patch) closes. Messages and reactions never wait.
    private func debounce(_ patch: WatchFrame, _ conversationId: String) async {
        guard filter.wants(.conversationUpdated) else { return }
        deleted.remove(conversationId)
        if var merged = pending[conversationId] {
            merged.unread = patch.unread ?? merged.unread
            merged.muted = patch.muted ?? merged.muted
            merged.pinned = patch.pinned ?? merged.pinned
            merged.title = patch.title ?? merged.title
            pending[conversationId] = merged
            return
        }
        let generation = (generations[conversationId] ?? 0) &+ 1
        generations[conversationId] = generation
        pending[conversationId] = patch
        let window = options.debounceMilliseconds
        guard window > 0 else { return await flush(conversationId, generation) }
        flushTasks[conversationId] = Task {
            try? await Task.sleep(for: .milliseconds(window))
            guard !Task.isCancelled else { return }
            await self.flush(conversationId, generation)
        }
    }

    /// Emits the window's patch only if, after the participants lookup, the window is still current and the
    /// Conversation was not deleted meanwhile.
    private func flush(_ conversationId: String, _ generation: UInt64) async {
        guard generations[conversationId] == generation, pending[conversationId] != nil else { return }
        let everyone = await participants(conversationId)
        guard generations[conversationId] == generation, !deleted.contains(conversationId),
              var update = pending.removeValue(forKey: conversationId) else { return }
        generations[conversationId] = generation &+ 1
        flushTasks[conversationId] = nil
        update.participants = everyone
        write(update)
    }

    /// Conversation members are cached until the Conversation changes; names are resolved on every event so
    /// a Contacts edit shows up on the next line.
    private func participants(_ conversationId: String) async -> [MessageParticipant] {
        if members[conversationId] == nil {
            let seen = try? await snapshot(conversationId)?.participants
            members[conversationId] = seen?.map { MessageParticipant(handle: $0.handle, isSelf: $0.isSelf) }
        }
        let everyone = SmithDeduplication.deduplicate(members[conversationId] ?? [])
        let named = renderer.names(for: everyone.map(\.handle))
        return everyone.map { MessageParticipant(handle: $0.handle, name: named[$0.handle], isSelf: $0.isSelf == true) }
    }

    private func warn(_ code: String, _ message: String) {
        if let line = renderer.warning(code, message) { emit(line) }
    }

    private func frame(_ type: WatchEventType, _ conversationId: String? = nil) -> WatchFrame {
        renderer.frame(type, conversationId)
    }

    private func write(_ frame: WatchFrame) {
        if let line = WatchFrameMapper.encode(frame) { emit(line) }
    }
}
