import SmithTestSupport
import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import Synchronization
import Testing

@Suite("Hosted Messages watch")
struct HostedMessagesWatchTests {
    @Test("A subscriber joining during the final stop waits for teardown and ignores stale callbacks")
    func joinDuringStop() async throws {
        let (release, gate) = AsyncStream<Void>.makeStream()
        let upstream = ReportingWatchEngine { for await _ in release {} }
        let broadcaster = MessagesWatchBroadcaster(upstream: upstream)
        let stop = try await broadcaster.startWatching(
            onEvent: { _ in }, onWarning: { _, _ in }, onFatalError: { _ in }
        )
        let oldReport = try #require(upstream.report.withLock { $0 })
        let closing = Task { await stop() }
        defer { gate.finish() }
        let deadline = ContinuousClock.now + .seconds(2)
        while upstream.stops.withLock({ $0 }) == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(upstream.stops.withLock { $0 } == 1)
        let warnings = Mutex(0)
        let joining = Task {
            try await broadcaster.startWatching(onEvent: { _ in }, onWarning: { _, _ in
                warnings.withLock { $0 += 1 }
            }, onFatalError: { _ in })
        }
        gate.finish()
        await closing.value
        let stopAgain = try await joining.value
        await stop()
        oldReport()
        #expect(warnings.withLock { $0 } == 0 && broadcaster.subscriberCount == 1)
        upstream.report.withLock { $0 }?()
        #expect(warnings.withLock { $0 } == 1)
        await stopAgain()
        #expect(upstream.stops.withLock { $0 } == 2 && broadcaster.subscriberCount == 0)
    }

    @Test("Canceling one watch keeps warnings and fatal delivery for its peer")
    func cancelOneSubscriber() async throws {
        let upstream = ReportingWatchEngine()
        let broadcaster = MessagesWatchBroadcaster(upstream: upstream)
        let service = MessagesWatchService(
            watchEngine: broadcaster, readEngine: FixtureMessagesReadEngine(),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted, cards: []))
        )
        let first = WatchOutput()
        let second = WatchOutput()
        let taskA = first.subscribe(service)
        let taskB = second.subscribe(service)
        defer { taskA.cancel(); taskB.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while !(first.contains("ready") && second.contains("ready")), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(first.contains("ready") && second.contains("ready"))
        taskA.cancel()
        #expect(try await taskA.value == .success)
        #expect(broadcaster.subscriberCount == 1 && upstream.stops.withLock { $0 } == 0)
        upstream.report.withLock { $0 }?()
        #expect(try await taskB.value == .runtimeOrUncertainFailure)
        #expect(second.contains("upstream_warning") && second.contains("watcher_died"))
        #expect(!first.contains("upstream_warning") && !first.contains("watcher_died"))
        #expect(broadcaster.subscriberCount == 0 && upstream.stops.withLock { $0 } == 1)
    }

    @Test("A dropped host socket ends only that watch without an overflow frame; its peer keeps streaming")
    func transportDisconnectIsNotOverflow() async throws {
        let chatID = "iMessage;-;+14155550905"
        let upstream = FixtureMessagesWatchEngine()
        let broadcaster = MessagesWatchBroadcaster(upstream: upstream)
        let service = MessagesWatchService(
            watchEngine: broadcaster, readEngine: FixtureMessagesReadEngine(),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted, cards: []))
        )
        let dropped = WatchOutput()
        let peer = WatchOutput()
        let droppedTask = dropped.subscribe(service)
        let peerTask = peer.subscribe(service)
        defer { droppedTask.cancel(); peerTask.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while !(dropped.contains("ready") && peer.contains("ready")), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(dropped.contains("ready") && peer.contains("ready"))
        // The host server cancels the stream handler when the client's socket closes.
        droppedTask.cancel()
        #expect(try await droppedTask.value == .success)
        #expect(!dropped.contains("watch_buffer_overflow") && broadcaster.subscriberCount == 1)
        upstream.sendLiveEvent(.messageDeleted(conversationId: chatID, messageId: "m-after-disconnect"))
        let peerDeadline = ContinuousClock.now + .seconds(3)
        while !peer.contains("m-after-disconnect"), ContinuousClock.now < peerDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(peer.contains("m-after-disconnect") && !dropped.contains("m-after-disconnect"))
        peerTask.cancel()
        #expect(try await peerTask.value == .success)
        #expect(upstream.stopCount == 1)
    }
}

private final class WatchOutput: Sendable {
    private let lines = Mutex<[String]>([])

    func contains(_ text: String) -> Bool { lines.withLock { $0.contains { $0.contains(text) } } }

    func subscribe(_ service: MessagesWatchService) -> Task<SmithExitCode, Error> {
        Task {
            try await service.run(.init(), emit: { line in
                self.lines.withLock { $0.append(line) }
            }, waitUntilCancelled: {
                let signal = AsyncStream<Void> { _ in }
                for await _ in signal {}
            })
        }
    }
}

private final class ReportingWatchEngine: MessagesWatchEngine {
    let report = Mutex<(@Sendable () -> Void)?>(nil)
    let stops = Mutex(0)
    let waitForStop: @Sendable () async -> Void

    init(waitForStop: @escaping @Sendable () async -> Void = {}) {
        self.waitForStop = waitForStop
    }

    func startWatching(onEvent: @escaping @Sendable (EngineWatchEvent) -> Void,
                       onWarning: @escaping @Sendable (String, String) -> Void,
                       onFatalError: @escaping @Sendable (String) -> Void) async throws -> @Sendable () async -> Void {
        report.withLock { callback in
            callback = {
                onWarning("upstream_warning", "Delayed update")
                onFatalError("Watcher stopped")
            }
        }
        return {
            self.stops.withLock { $0 += 1 }
            await self.waitForStop()
        }
    }

    func conversationSnapshot(conversationId: String) async throws -> EngineConversationSnapshot? { nil }
    func hydrateMessage(conversationId: String, messageGuid: String) async throws -> EngineMessageSnapshot? { nil }
}
