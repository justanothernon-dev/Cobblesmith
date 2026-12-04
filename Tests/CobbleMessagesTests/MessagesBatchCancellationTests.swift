import SmithTestSupport
import Foundation
import SmithCore
import SmithIdentity
import CobbleMessages
import Testing

@Suite("Messages batch target cancellation")
struct MessagesBatchCancellationTests {
    @Test("A timed-out mark-read target that returns late starts no further Messages action")
    func timedOutMarkReadStartsNoSecondAction() async throws {
        let slow = "iMessage;-;+14155550951"
        let next = "iMessage;-;+14155550952"
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(id: slow, rowId: 1, participants: [.init(handle: "+14155550951")]),
            EngineConversationSnapshot(id: next, rowId: 2, participants: [.init(handle: "+14155550952")])
        ])
        let engine = FixtureMessagesAdvancedWriteEngine(
            unreadQueues: [slow: [true], next: [false]],
            lateReadReceiptTargets: [slow: .milliseconds(300)]
        )
        let service = MessagesAdvancedWriteService(
            writeEngine: engine,
            readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            runtime: FixtureSecondaryMessagesRuntime(),
            batchTargetTimeout: .milliseconds(80)
        )

        let output = try await service.markRead(MessagesBatchTargetOptions(targets: [slow, next]))
        #expect(output.results.map(\.conversationId) == [slow, next])
        #expect(output.results[0].status == "failed")
        #expect(output.results[0].error?.code == "target_timeout")
        #expect(output.results[0].retrySafe == false)
        #expect(output.results[1].status == "verified")

        // Let the abandoned first target finish its late read receipt and any follow-on work.
        try await Task.sleep(for: .milliseconds(600))
        let slowActions = engine.actionLog.filter { $0.hasSuffix(slow) }
        #expect(slowActions == ["sendReadReceipt:\(slow)"])
    }
}
