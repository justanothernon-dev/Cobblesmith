import Foundation
import GrannyCore

/// Deterministic in-memory `MessagesWatchStore` for replay and restore-guard tests.
public final class FixtureMessagesWatchStore: MessagesWatchStore, @unchecked Sendable {
    private let lock = NSLock()
    private var maxRowIdValue: Int64
    private var rowsValue: [ReplayRowSnapshot]

    public init(maxRowId: Int64 = 0, rows: [ReplayRowSnapshot] = []) {
        self.maxRowIdValue = maxRowId
        self.rowsValue = rows
    }

    public func currentMaxMessageRowId() throws -> Int64 {
        lock.withLock { maxRowIdValue }
    }

    public func rowsAfter(rowId: Int64, conversationGuids: Set<String>?) throws -> [ReplayRowSnapshot] {
        lock.withLock {
            rowsValue
                .filter { row in
                    row.rowId > rowId && (conversationGuids == nil || conversationGuids!.contains(row.conversationId))
                }
                .sorted { $0.rowId < $1.rowId }
        }
    }
}

/// Deterministic in-memory `MessagesWatchEngine` for passive NDJSON watch tests.
public final class FixtureMessagesWatchEngine: MessagesWatchEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (EngineWatchEvent) -> Void)?
    private var conversations: [String: EngineConversationSnapshot]
    private var hydratedMessages: [String: EngineMessageSnapshot]
    private var preReadyEvents: [EngineWatchEvent]
    private var stopCountValue = 0

    public var stopCount: Int { lock.withLock { stopCountValue } }

    public init(
        conversations: [EngineConversationSnapshot] = [],
        hydratedMessages: [EngineMessageSnapshot] = [],
        preReadyEvents: [EngineWatchEvent] = []
    ) {
        self.conversations = Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, $0) })
        self.hydratedMessages = Dictionary(uniqueKeysWithValues: hydratedMessages.map { ($0.id, $0) })
        self.preReadyEvents = preReadyEvents
    }

    public func startWatching(
        onEvent: @escaping @Sendable (EngineWatchEvent) -> Void
    ) async throws -> @Sendable () async -> Void {
        let initial = lock.withLock { () -> [EngineWatchEvent] in
            self.handler = onEvent
            let queued = self.preReadyEvents
            self.preReadyEvents = []
            return queued
        }
        for event in initial {
            onEvent(event)
        }
        return { [weak self] in
            self?.lock.withLock {
                self?.handler = nil
                self?.stopCountValue += 1
            }
        }
    }

    public func sendLiveEvent(_ event: EngineWatchEvent) {
        let active = lock.withLock { handler }
        active?(event)
    }

    public func hydrateMessage(conversationId: String, messageGuid: String) async throws -> EngineMessageSnapshot? {
        _ = conversationId
        return lock.withLock { hydratedMessages[messageGuid] }
    }

    public func conversationSnapshot(conversationId: String) async throws -> EngineConversationSnapshot? {
        lock.withLock { conversations[conversationId] }
    }
}

/// Stateless passive NDJSON event watcher for `granny messages watch`.
public struct MessagesWatchService: Sendable {
    private let watchEngine: any MessagesWatchEngine
    private let watchStore: any MessagesWatchStore
    private let readEngine: any MessagesReadEngine
    private let contactResolver: ContactResolver
    private let now: @Sendable () -> Date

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
        _ = (options, emit, waitUntilCancelled, watchEngine, watchStore, readEngine, contactResolver, now)
        throw GrannyError(
            code: "not_implemented",
            message: "MessagesWatchService.run is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}

extension SQLiteChatStore: MessagesWatchStore {
    public func currentMaxMessageRowId() throws -> Int64 {
        throw GrannyError(
            code: "not_implemented",
            message: "SQLiteChatStore.currentMaxMessageRowId is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func rowsAfter(rowId: Int64, conversationGuids: Set<String>?) throws -> [ReplayRowSnapshot] {
        _ = (rowId, conversationGuids)
        throw GrannyError(
            code: "not_implemented",
            message: "SQLiteChatStore.rowsAfter is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
