import SmithTestSupport
import Foundation
import SmithCore
import SmithIdentity
import CobbleMessages
import Testing

@Suite("Unified Messages Host Acceptance")
struct UnifiedMessagesHostAcceptanceTests {
    @Test("Reads and dry-runs stay passive while writes lazily launch secondary and run alongside concurrent reads")
    func passiveReadsLazySecondaryLaunchAndConcurrentReads() async throws {
        let chatID = "iMessage;-;+14155550931"
        let secondary = FixtureSecondaryController()
        let contacts = FixtureContactStore(status: .granted, cards: [
            ContactCard(id: "c-1", displayName: "Riley Sample", phoneHandles: ["+14155550931"])
        ])
        let resolver = ContactResolver(store: contacts)
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(
                id: chatID, rowId: 1, timestamp: Date(),
                participants: [EngineParticipantSnapshot(handle: "+14155550931")]
            )
        ])
        let writeEngine = SlowFixtureWriteEngine(delayMilliseconds: 0, holdUntilReleased: true)
        let watch = MessagesWatchBroadcaster(upstream: CountingWatchEngine())
        let coordinator = MessagesHostCoordinator(
            readEngine: readEngine, writeEngine: writeEngine, watchBroadcaster: watch,
            contactResolver: resolver, runtime: FixtureSecondaryMessagesRuntime(), secondaryController: secondary
        )

        _ = try await coordinator.performRead { try await $0.recent(MessagesReadOptions()) }
        _ = try await coordinator.performWrite(primaryInstance: false, dryRun: true) { service in
            try await service.send(MessagesSendOptions(target: chatID, texts: ["Preview"], dryRun: true))
        }
        #expect(secondary.launchCount == 0 && !coordinator.isSecondaryActive)

        async let slowWrite = coordinator.performWrite(primaryInstance: false, dryRun: false) { service in
            try await service.send(MessagesSendOptions(target: chatID, texts: ["Hello"]))
        }
        await writeEngine.waitUntilSendStarts()
        async let concurrentRead = coordinator.performRead { try await $0.recent(MessagesReadOptions()) }

        let readOut = try await concurrentRead
        #expect(writeEngine.isSendInFlight)
        writeEngine.releaseSend()
        let writeOut = try await slowWrite
        #expect(readOut.resolvedExitCode == .success && writeOut.resolvedExitCode == .success)
        #expect(secondary.launchCount == 1 && coordinator.isSecondaryActive)
        #expect(contacts.enumerateCallCount <= 1)
        try await coordinator.shutdown()
    }

    @Test("secondaryIdleTimeout tears down secondary while keeping caches warm, and relaunches on next write")
    func secondaryIdleTimeoutTeardownRelaunchAndLiveConfigUpdate() async throws {
        let chatID = "iMessage;-;+14155550932"
        let secondary = FixtureSecondaryController()
        let contacts = FixtureContactStore(status: .granted, cards: [
            ContactCard(id: "c-2", displayName: "Quinn Sample", phoneHandles: ["+14155550932"])
        ])
        let resolver = ContactResolver(store: contacts)
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(
                id: chatID, rowId: 1, timestamp: Date(),
                participants: [EngineParticipantSnapshot(handle: "+14155550932")]
            )
        ])
        let config = SmithConfig(messages: CobbleMessagesConfig(secondaryIdleTimeout: "1s"))
        let coordinator = MessagesHostCoordinator(
            readEngine: readEngine, writeEngine: SlowFixtureWriteEngine(delayMilliseconds: 10),
            watchBroadcaster: MessagesWatchBroadcaster(upstream: CountingWatchEngine()),
            contactResolver: resolver, runtime: FixtureSecondaryMessagesRuntime(),
            secondaryController: secondary, config: config
        )

        _ = try await coordinator.performRead { try await $0.recent(MessagesReadOptions()) }
        let scansBefore = contacts.enumerateCallCount
        _ = try await coordinator.performWrite(primaryInstance: false, dryRun: false) { service in
            try await service.send(MessagesSendOptions(target: chatID, texts: ["First"]))
        }
        #expect(secondary.launchCount == 1 && coordinator.isSecondaryActive)

        let disposed = try await waitFor(timeout: .seconds(3)) { secondary.disposeCount == 1 }
        #expect(disposed && !coordinator.isSecondaryActive)

        _ = try await coordinator.performRead { try await $0.recent(MessagesReadOptions()) }
        #expect(contacts.enumerateCallCount == scansBefore)

        await coordinator.updateConfig(SmithConfig(messages: CobbleMessagesConfig(secondaryIdleTimeout: "0s")))
        _ = try await coordinator.performWrite(primaryInstance: false, dryRun: false) { service in
            try await service.send(MessagesSendOptions(target: chatID, texts: ["Second"]))
        }
        #expect(secondary.launchCount == 2)
        #expect(try await waitFor(timeout: .seconds(2)) {
            secondary.disposeCount == 2 && !coordinator.isSecondaryActive
        })
        try await coordinator.shutdown()
    }

    @Test("Switching primaryInstance flips in-place inside serialized write lane without dropping warm caches")
    func inPlacePrimaryInstanceSwitchingPreservesWarmCaches() async throws {
        let chatID = "iMessage;-;+14155550933"
        let secondary = FixtureSecondaryController()
        let contacts = FixtureContactStore(status: .granted, cards: [
            ContactCard(id: "c-3", displayName: "Avery Sample", phoneHandles: ["+14155550933"])
        ])
        let resolver = ContactResolver(store: contacts)
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(
                id: chatID, rowId: 1, timestamp: Date(),
                participants: [EngineParticipantSnapshot(handle: "+14155550933")]
            )
        ])
        let coordinator = MessagesHostCoordinator(
            readEngine: readEngine, writeEngine: SlowFixtureWriteEngine(delayMilliseconds: 10),
            watchBroadcaster: MessagesWatchBroadcaster(upstream: CountingWatchEngine()),
            contactResolver: resolver, runtime: FixtureSecondaryMessagesRuntime(), secondaryController: secondary
        )

        _ = try await coordinator.performRead { try await $0.recent(MessagesReadOptions()) }
        let scansBefore = contacts.enumerateCallCount

        _ = try await coordinator.performWrite(primaryInstance: false, dryRun: false) { service in
            try await service.send(MessagesSendOptions(target: chatID, texts: ["Secondary"]))
        }
        #expect(secondary.launchCount == 1 && secondary.useSecondaryInstance)

        _ = try await coordinator.performWrite(primaryInstance: true, dryRun: false) { service in
            try await service.send(MessagesSendOptions(target: chatID, texts: ["Primary"]))
        }
        #expect(secondary.disposeCount == 1 && !secondary.useSecondaryInstance && coordinator.currentPrimaryInstance)

        _ = try await coordinator.performWrite(primaryInstance: false, dryRun: false) { service in
            try await service.send(MessagesSendOptions(target: chatID, texts: ["Back"]))
        }
        #expect(secondary.launchCount == 2 && secondary.useSecondaryInstance && !coordinator.currentPrimaryInstance)
        #expect(contacts.enumerateCallCount == scansBefore)
        try await coordinator.shutdown()
    }

    @Test("Shared MessagesWatchBroadcaster fans out independently across late-joining multi-agent watchers")
    func multiAgentWatchBroadcasterFanOutAndLifecycle() async throws {
        let now = Date()
        let (chatA, chatB) = ("iMessage;-;+14155550941", "iMessage;-;+14155550942")
        let convA = EngineConversationSnapshot(id: chatA, rowId: 1, timestamp: now,
                                               participants: [EngineParticipantSnapshot(handle: "+14155550941")])
        let convB = EngineConversationSnapshot(id: chatB, rowId: 2, timestamp: now,
                                               participants: [EngineParticipantSnapshot(handle: "+14155550942")])
        let watchStore = FixtureMessagesWatchStore(
            maxRowId: 20, rows: [ReplayRowSnapshot(rowId: 11, messageGuid: "m-11", conversationId: chatA)]
        )
        let upstream = CountingWatchEngine(
            store: watchStore,
            conversations: [convA, convB],
            hydratedMessages: [liveMsg(id: "m-11", row: 11, chat: chatA, handle: "+14155550941", text: "Replay A")]
        )
        let broadcaster = MessagesWatchBroadcaster(upstream: upstream)
        let service = MessagesWatchService(
            watchEngine: broadcaster,
            readEngine: FixtureMessagesReadEngine(conversations: [convA, convB])
        )
        let (linesA, linesB, gateA, gateB) = (LineBucket(), LineBucket(), AsyncGate(), AsyncGate())

        let taskA = Task {
            try await service.run(MessagesWatchOptions(chatTargets: [chatA], afterRowId: 10, debounceMilliseconds: 0),
                                  emit: { linesA.append($0) }, waitUntilCancelled: { await gateA.wait() })
        }
        #expect(try await waitFor(timeout: .seconds(2)) { linesA.contains(#""type":"ready""#) })
        #expect(upstream.startCount == 1 && broadcaster.subscriberCount == 1 && linesA.contains("Replay A"))

        let taskB = Task {
            try await service.run(MessagesWatchOptions(chatTargets: [chatB], afterRowId: 20, debounceMilliseconds: 0),
                                  emit: { linesB.append($0) }, waitUntilCancelled: { await gateB.wait() })
        }
        #expect(try await waitFor(timeout: .seconds(2)) { linesB.contains(#""type":"ready""#) })
        #expect(upstream.startCount == 1 && broadcaster.subscriberCount == 2)

        upstream.emit(.messageUpserted(conversationId: chatA,
                                       message: liveMsg(id: "m-21", row: 21, chat: chatA, handle: "+14155550941",
                                                        text: "Live A")))
        upstream.emit(.messageUpserted(conversationId: chatB,
                                       message: liveMsg(id: "m-22", row: 22, chat: chatB, handle: "+14155550942",
                                                        text: "Live B")))
        #expect(try await waitFor(timeout: .seconds(2)) { linesA.contains("Live A") && linesB.contains("Live B") })
        #expect(!linesA.contains("Live B") && !linesB.contains("Live A"))

        gateA.open()
        _ = try await taskA.value
        #expect(upstream.stopCount == 0 && broadcaster.subscriberCount == 1)

        upstream.emit(.messageUpserted(conversationId: chatB,
                                       message: liveMsg(id: "m-23", row: 23, chat: chatB, handle: "+14155550942",
                                                        text: "Live B2")))
        #expect(try await waitFor(timeout: .seconds(2)) { linesB.contains("Live B2") })

        gateB.open()
        _ = try await taskB.value
        #expect(upstream.stopCount == 1 && broadcaster.subscriberCount == 0)
    }

    @Test("Post-dispatch host disconnect during serialized write fails as Uncertain Write (exit 5, retrySafe false)")
    func postDispatchDisconnectProducesUncertainWrite() async throws {
        let dir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("gum-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = PermissionHostPaths(
            socketURL: dir.appendingPathComponent("host.sock"),
            stateURL: dir.appendingPathComponent("host.json")
        )
        let server = PermissionHostServer(paths: paths, buildCommit: "c-unc", oneShotHandler: { _, _ in
            throw SmithError(code: "uncertain_write", message: "Lost post-dispatch receipt.",
                              exitCode: .runtimeOrUncertainFailure, retrySafe: false)
        })
        try server.start()
        defer { Task { await server.stop() } }

        let client = PermissionHostClient(paths: paths, buildCommit: "c-unc")
        let err = await #expect(throws: SmithError.self) {
            _ = try await client.sendOneShot(PermissionHostWireRequest(
                kind: .oneShot, lane: .serializedWrite, buildCommit: "c-unc",
                callerCwd: dir.path, callerInteractiveTTY: false, arguments: ["messages", "send"]
            ))
        }
        #expect(err?.exitCode == .runtimeOrUncertainFailure && err?.retrySafe == false)
        let resolved = SmithPaths.resolvePath("photo.jpg", relativeTo: "/tmp/caller-folder")
        #expect(resolved == "/tmp/caller-folder/photo.jpg")
    }
}

private func liveMsg(
    id: String, row: Int64, chat: String, handle: String, text: String
) -> EngineMessageSnapshot {
    EngineMessageSnapshot(
        id: id, rowId: row, threadId: chat, timestamp: Date(),
        senderHandle: handle, isFromMe: false, text: text
    )
}

private func waitFor(timeout: Duration, condition: @Sendable () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try await Task.sleep(for: .milliseconds(25))
    }
    return condition()
}

private final class FixtureSecondaryController: MessagesSecondaryController, @unchecked Sendable {
    private let lock = NSLock()
    private var active = false
    private var secondaryMode = true
    private var launches = 0
    private var disposes = 0

    var isActive: Bool { lock.withLock { active } }
    var useSecondaryInstance: Bool { lock.withLock { secondaryMode } }
    var launchCount: Int { lock.withLock { launches } }
    var disposeCount: Int { lock.withLock { disposes } }

    func ensureReady(primaryInstance: Bool) async throws {
        lock.withLock {
            if primaryInstance {
                if active {
                    active = false
                    disposes += 1
                }
                secondaryMode = false
            } else {
                secondaryMode = true
                if !active {
                    active = true
                    launches += 1
                }
            }
        }
    }

    func disposeSecondary() async throws {
        lock.withLock {
            if active {
                active = false
                disposes += 1
            }
        }
    }
}

private final class SlowFixtureWriteEngine: MessagesWriteEngine, @unchecked Sendable {
    private let lock = NSLock()
    private let delayMilliseconds: Int
    private let holdUntilReleased: Bool
    private let started = AsyncStream<Void>.makeStream()
    private let release = AsyncStream<Void>.makeStream()
    private var inFlight = false
    var isSendInFlight: Bool { lock.withLock { inFlight } }

    init(delayMilliseconds: Int, holdUntilReleased: Bool = false) {
        self.delayMilliseconds = delayMilliseconds
        self.holdUntilReleased = holdUntilReleased
    }

    func waitUntilSendStarts() async {
        for await _ in started.stream {}
    }

    func releaseSend() {
        release.continuation.finish()
    }

    func sendMessage(
        conversationId: String, text: String?, filePath: String?, quotedMessageId: String?
    ) async throws -> EngineSendOutcome {
        lock.withLock { inFlight = true }
        started.continuation.finish()
        defer { lock.withLock { inFlight = false } }
        if holdUntilReleased {
            for await _ in release.stream {}
        } else if delayMilliseconds > 0 {
            try? await Task.sleep(for: .milliseconds(delayMilliseconds))
        }
        return .verified(messageId: "m-sent-\(UUID().uuidString.prefix(4))")
    }

    func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome { .acceptedWithoutId }
    func sendReadReceipt(conversationId: String) async throws {}
    func isConversationUnread(conversationId: String) async throws -> Bool { false }
    func newestIncomingMessages(conversationId: String, afterMessageId: String) async throws
        -> [SmithErrorMessagePreview] { [] }
    func matchingConversations(normalizedHandles: Set<String>) async throws -> [ParticipantConversationSnapshot] { [] }
    func dispose() async throws {}
}

private final class CountingWatchEngine: WatchEngineFixture, @unchecked Sendable {
    let store: FixtureMessagesWatchStore
    private let lock = NSLock()
    private var handler: (@Sendable (EngineWatchEvent) -> Void)?
    private let conversations: [String: EngineConversationSnapshot]
    private let hydrated: [String: EngineMessageSnapshot]
    private var starts = 0
    private var stops = 0

    var startCount: Int { lock.withLock { starts } }
    var stopCount: Int { lock.withLock { stops } }

    init(store: FixtureMessagesWatchStore = .init(), conversations: [EngineConversationSnapshot] = [],
         hydratedMessages: [EngineMessageSnapshot] = []) {
        self.store = store
        self.conversations = Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, $0) })
        self.hydrated = Dictionary(uniqueKeysWithValues: hydratedMessages.map { ($0.id, $0) })
    }

    func startWatching(
        onEvent: @escaping @Sendable (EngineWatchEvent) -> Void
    ) async throws -> @Sendable () async -> Void {
        lock.withLock {
            starts += 1
            handler = onEvent
        }
        return { [weak self] in
            self?.lock.withLock {
                self?.stops += 1
                self?.handler = nil
            }
        }
    }

    func emit(_ event: EngineWatchEvent) { lock.withLock { handler }?(event) }
    func hydrateMessage(conversationId: String, messageGuid: String) async throws -> EngineMessageSnapshot? {
        hydrated[messageGuid]
    }
    func conversationSnapshot(conversationId: String) async throws -> EngineConversationSnapshot? {
        conversations[conversationId]
    }
}

private final class LineBucket: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    func contains(_ needle: String) -> Bool { lock.withLock { lines.contains { $0.contains(needle) } } }
}

private final class AsyncGate: @unchecked Sendable {
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    init() { (stream, continuation) = AsyncStream.makeStream(of: Void.self) }
    func wait() async { for await _ in stream {} }
    func open() { continuation.finish() }
}
