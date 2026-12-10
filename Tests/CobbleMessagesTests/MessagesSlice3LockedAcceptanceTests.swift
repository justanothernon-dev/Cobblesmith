@testable import CobbleMessages
import Foundation
import PlatformSDK
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

private var slice3RepoRoot: URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func readSlice3Source(_ relativePath: String) throws -> String {
    try String(contentsOf: slice3RepoRoot.appendingPathComponent(relativePath), encoding: .utf8)
}

extension MessagesWatchAcceptanceTests {
    @Test("S-09: Live-only watch removes replay flags/files, validates --chat before subscribing, and uses full render")
    func s09_liveOnlyWatchFiltersRenderingAndOverflowWire() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s09-cli-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let replayRejected = try await TestCLI.runIsolated(
            binary, ["messages", "watch", "--after-rowid", "10"], home: home.path
        )
        #expect(replayRejected.exitCode == SmithExitCode.usageError.rawValue)

        for removed in [
            "Sources/CobbleMessages/Watch/SQLiteChatStore+Watch.swift",
            "Tests/CobbleMessagesTests/FixtureMessagesWatchStore.swift"
        ] {
            #expect(!FileManager.default.fileExists(atPath: slice3RepoRoot.appendingPathComponent(removed).path))
        }

        let watchDir = slice3RepoRoot.appendingPathComponent("Sources/CobbleMessages/Watch", isDirectory: true)
        let enumerator = FileManager.default.enumerator(at: watchDir, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let src = try String(contentsOf: url, encoding: .utf8)
            for forbidden in ["replayAndAnnounceReady", "highWaterRowId", "unjoinedMinimumRowId", "afterRowId"] {
                #expect(!src.contains(forbidden), "Stale \(forbidden) in \(url.lastPathComponent)")
            }
        }
        #expect(WatchEventType.allCases.count == 9)
        let parsed = try MessagesWatchOptions.parseEventTypes(["ready,warning"])
        #expect(parsed == Set([.ready, .warning]))

        let framesSource = try readSlice3Source("Sources/CobbleMessages/Watch/MessagesWatchFrames.swift")
        #expect(framesSource.contains("makeMessage("))

        try await verifyPreSubscribeChatAndReadyFrame()
    }

    private func verifyPreSubscribeChatAndReadyFrame() async throws {
        let chatID = "iMessage;-;+14155550901"
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(
                id: chatID, rowId: 1, timestamp: Date(),
                participants: [EngineParticipantSnapshot(handle: "+14155550901")]
            )
        ])
        let watchEngine = FixtureMessagesWatchEngine()
        let service = MessagesWatchService(
            watchEngine: watchEngine, readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted))
        )

        let missingErr = await #expect(throws: SmithError.self) {
            _ = try await service.run(
                MessagesWatchOptions(chatTargets: ["+14155559999"], debounceMilliseconds: 0),
                emit: { _ in }, waitUntilCancelled: {}
            )
        }
        #expect(missingErr?.exitCode == .notFound)
        #expect(watchEngine.stopCount == 0)

        let (lines, gate) = (S09LineCollector(), S09Gate())
        let task = Task {
            try await service.run(
                MessagesWatchOptions(chatTargets: [chatID], debounceMilliseconds: 0),
                emit: { lines.append($0) }, waitUntilCancelled: { await gate.wait() }
            )
        }
        #expect(try await s09WaitUntil { lines.contains(#""type":"ready""#) })
        let readyLine = try #require(lines.all.first)
        #expect(!readyLine.contains("highWaterRowId") && !readyLine.contains("replayed"))
        gate.open()
        #expect(try await task.value == .success)
    }
}

extension MessagesWatchUnitTests {
    @Test("S-09: Read-only update patches are filtered, bare-GUID rowIds used, and debounce drops post-delete updates")
    func s09_watchReadPatchTypedRemovalAndAsyncDebounce() async throws {
        let engine = LiveBeeperMessagesWatchEngine()
        let readOnlyEvents = await engine.map(.updateMessages(threadID: "iMessage;-;+14155550902", patches: [[
            "id": "m-read-only", "seen": true, "isDelivered": true, "behavior": "silent", "isErrored": false
        ]]))
        #expect(readOnlyEvents.isEmpty)

        let watchEngineSrc = try readSlice3Source("Sources/CobbleMessages/Watch/LiveBeeperMessagesEngine+Watch.swift")
        #expect(watchEngineSrc.contains("messageRowIds(guids:"))
        #expect(watchEngineSrc.contains("unkeyed_reaction_removal"))

        let chatID = "iMessage;-;+14155550903"
        let watchEngine = FixtureMessagesWatchEngine()
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(
                id: chatID, rowId: 1, timestamp: Date(),
                participants: [EngineParticipantSnapshot(handle: "+14155550903")]
            )
        ])
        let service = MessagesWatchService(
            watchEngine: watchEngine, readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted))
        )
        let (lines, gate) = (S09LineCollector(), S09Gate())
        let task = Task {
            try await service.run(
                MessagesWatchOptions(debounceMilliseconds: 40),
                emit: { lines.append($0) }, waitUntilCancelled: { await gate.wait() }
            )
        }
        #expect(try await s09WaitUntil { lines.contains(#""type":"ready""#) })
        watchEngine.sendLiveEvent(.conversationUpdated(conversationId: chatID, unread: true, muted: nil,
                                                       pinned: nil, title: nil))
        watchEngine.sendLiveEvent(.conversationDeleted(conversationId: chatID))
        #expect(try await s09WaitUntil { lines.contains(#""type":"conversation.deleted""#) })
        try await Task.sleep(for: .milliseconds(80))
        gate.open()
        #expect(try await task.value == .success)
        let emitted = lines.all
        let deletedIdx = try #require(emitted.firstIndex { $0.contains(#""type":"conversation.deleted""#) })
        let updatesAfterDelete = emitted[(deletedIdx + 1)...].filter { $0.contains(#""type":"conversation.updated""#) }
        #expect(updatesAfterDelete.isEmpty)
    }
}

extension HostedMessagesWatchTests {
    @Test("S-09: Bounded domain inbox emits terminal watch_buffer_overflow exit 5 while isolating fast peer")
    func s09_watchMultiSubscriberOverflowAndTransportDisconnect() async throws {
        let chatID = "iMessage;-;+14155550904"
        let watchEngine = FixtureMessagesWatchEngine()
        let service = MessagesWatchService(
            watchEngine: MessagesWatchBroadcaster(upstream: watchEngine),
            readEngine: FixtureMessagesReadEngine(conversations: [
                EngineConversationSnapshot(
                    id: chatID, rowId: 1, timestamp: Date(),
                    participants: [EngineParticipantSnapshot(handle: "+14155550904")]
                )
            ]),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted))
        )
        let (slowLines, fastLines) = (S09LineCollector(), S09LineCollector())
        let (slowGate, fastGate) = (S09Gate(), S09Gate())
        let (slowBlock, slowBlocked) = (DispatchSemaphore(value: 0), S09Flag())

        let slowTask = Task {
            try await service.run(MessagesWatchOptions(debounceMilliseconds: 0), emit: { line in
                slowLines.append(line)
                if !line.contains(#""type":"ready""#), slowBlocked.claim() {
                    _ = slowBlock.wait(timeout: .now() + .seconds(3))
                }
            }, waitUntilCancelled: { await slowGate.wait() })
        }
        let fastTask = Task {
            try await service.run(MessagesWatchOptions(debounceMilliseconds: 0),
                                  emit: { fastLines.append($0) }, waitUntilCancelled: { await fastGate.wait() })
        }
        defer { slowBlock.signal(); slowGate.open(); fastGate.open() }

        #expect(try await s09WaitUntil {
            slowLines.contains(#""type":"ready""#) && fastLines.contains(#""type":"ready""#)
        })
        for idx in 1...200 {
            watchEngine.sendLiveEvent(.messageDeleted(conversationId: chatID, messageId: "m-\(idx)"))
        }
        #expect(try await s09WaitUntil { fastLines.contains("m-200") })
        for idx in 201...310 {
            watchEngine.sendLiveEvent(.messageDeleted(conversationId: chatID, messageId: "m-\(idx)"))
        }
        #expect(try await s09WaitUntil { fastLines.contains("m-310") })
        slowBlock.signal()
        try await Task.sleep(for: .milliseconds(80))
        slowGate.open()
        #expect(try await slowTask.value == .runtimeOrUncertainFailure)
        #expect(slowLines.contains("watch_buffer_overflow"))

        watchEngine.sendLiveEvent(.messageDeleted(conversationId: chatID, messageId: "m-after-peer-overflow"))
        #expect(try await s09WaitUntil { fastLines.contains("m-after-peer-overflow") })
        fastGate.open()
        #expect(try await fastTask.value == .success)
    }
}

private final class S09LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    var all: [String] { lock.withLock { values } }
    func append(_ line: String) { lock.withLock { values.append(line) } }
    func contains(_ needle: String) -> Bool { lock.withLock { values.contains { $0.contains(needle) } } }
}

private final class S09Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.withLock {
            guard !claimed else { return false }
            claimed = true
            return true
        }
    }
}

private final class S09Gate: @unchecked Sendable {
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    init() { (stream, continuation) = AsyncStream.makeStream(of: Void.self) }
    func wait() async { for await _ in stream {} }
    func open() { continuation.finish() }
}

private func s09WaitUntil(timeout: Duration = .seconds(3), _ predicate: @Sendable () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if predicate() { return true }
        try await Task.sleep(for: .milliseconds(20))
    }
    return predicate()
}
