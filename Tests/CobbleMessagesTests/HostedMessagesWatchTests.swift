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
        let stop = try await broadcaster.startWatching { _ in }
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

    @Test("Canceling one watch preserves multipart replay, warnings and fatal delivery for its peer")
    func cancelOneSubscriber() async throws {
        let store = FixtureMessagesWatchStore(maxRowId: 1, rows: [
            .init(rowId: 1, messageGuid: "part", conversationId: "fixture")
        ])
        let upstream = ReportingWatchEngine(store: store)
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
        #expect(first.contains("part_1") && second.contains("part_1"))
        taskA.cancel()
        #expect(try await taskA.value == .success)
        #expect(broadcaster.subscriberCount == 1 && upstream.stops.withLock { $0 } == 0)
        upstream.report.withLock { $0 }?()
        #expect(try await taskB.value == .runtimeOrUncertainFailure)
        #expect(second.contains("upstream_warning") && second.contains("watcher_died"))
        #expect(!first.contains("upstream_warning") && !first.contains("watcher_died"))
        #expect(broadcaster.subscriberCount == 0 && upstream.stops.withLock { $0 } == 1)
    }
}

private final class WatchOutput: Sendable {
    private let lines = Mutex<[String]>([])

    func contains(_ text: String) -> Bool { lines.withLock { $0.contains { $0.contains(text) } } }

    func subscribe(_ service: MessagesWatchService) -> Task<SmithExitCode, Error> {
        Task {
            try await service.run(.init(afterRowId: 0), emit: { line in
                self.lines.withLock { $0.append(line) }
            }, waitUntilCancelled: {
                let signal = AsyncStream<Void> { _ in }
                for await _ in signal {}
            })
        }
    }
}

private final class ReportingWatchEngine: WatchEngineFixture {
    let store: FixtureMessagesWatchStore
    let report = Mutex<(@Sendable () -> Void)?>(nil)
    let stops = Mutex(0)
    let waitForStop: @Sendable () async -> Void

    init(store: FixtureMessagesWatchStore = .init(), waitForStop: @escaping @Sendable () async -> Void = {}) {
        self.store = store
        self.waitForStop = waitForStop
    }

    func startWatching(onEvent: @escaping @Sendable (EngineWatchEvent) -> Void) async throws
        -> @Sendable () async -> Void { throw POSIXError(.ENOTSUP) }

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
    func hydrateMultipartMessages(conversationId: String, messageGuid: String) async throws -> [EngineMessageSnapshot] {
        [messageGuid, messageGuid + "_1"].map {
            .init(id: $0, rowId: 1, threadId: conversationId, timestamp: Date(),
                  senderHandle: "fixture@example.invalid", isFromMe: false, text: $0)
        }
    }
}
