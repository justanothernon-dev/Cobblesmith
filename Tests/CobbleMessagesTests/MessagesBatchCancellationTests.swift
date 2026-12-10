import SmithTestSupport
import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import Testing

@Suite("Messages batch sequencing on the Write Lane")
struct MessagesBatchCancellationTests {
    private let slow = "iMessage;-;+14155550951"
    private let next = "iMessage;-;+14155550952"

    private func harness() -> (FixtureMessagesReadEngine, FixtureMessagesWriteEngine) {
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(id: slow, rowId: 1, participants: [.init(handle: "+14155550951")]),
            EngineConversationSnapshot(id: next, rowId: 2, participants: [.init(handle: "+14155550952")])
        ])
        let engine = FixtureMessagesWriteEngine(readStates: [slow: .unread, next: .unread],
                                                lateTargets: [slow: .milliseconds(300)])
        return (readEngine, engine)
    }

    @Test("S-13: cancelling during a non-cooperative item waits for it and never dispatches the next")
    func cancelledBatchStartsNoSecondDispatch() async throws {
        let (readEngine, engine) = harness()
        let service = MessagesWriteService(
            writeEngine: engine, readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)), isScreenLocked: { false }
        )
        let task = Task { try await service.markRead(MessagesBatchTargetOptions(targets: [slow, next])) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let output = try await task.value
        #expect(output.results.map(\.status) == ["verified", "not_sent"])
        #expect(output.results[1].retrySafe == true && output.resolvedExitCode == .runtimeOrUncertainFailure)
        try await Task.sleep(for: .milliseconds(400))
        #expect(engine.actionLog == ["sendReadReceipt:\(slow)"])
    }

    @Test("S-13: the Write Lane stays held until a batch's late item returns")
    func laneHeldUntilLateItemReturns() async throws {
        let (readEngine, engine) = harness()
        let processes = try SimulatedMessagesProcesses()
        let coordinator = MessagesHostCoordinator(
            readEngine: readEngine, writeEngine: engine,
            watchBroadcaster: MessagesWatchBroadcaster(upstream: FixtureMessagesWatchEngine()),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            probe: processes.makeProbe()
        )
        let targets = (slow, next)
        async let batch = coordinator.performWrite { service -> Date in
            _ = try await service.markRead(.init(targets: [targets.0]))
            return Date()
        }
        try await Task.sleep(for: .milliseconds(50))
        async let second = coordinator.performWrite { service -> Date in
            let started = Date()
            _ = try await service.mute(.init(targets: [targets.1]))
            return started
        }
        let (finished, started) = try await (batch, second)
        #expect(started >= finished)
        #expect(engine.actionLog == ["sendReadReceipt:\(slow)", "mute:\(next)"])
        try await coordinator.shutdown()
    }
}
