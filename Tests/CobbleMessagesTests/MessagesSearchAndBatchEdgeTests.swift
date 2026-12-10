import SmithTestSupport
import Foundation
@testable import SmithCore
import SmithIdentity
@testable import CobbleMessages
import SQLite3
import Testing

private struct CustomTextError: Error, CustomStringConvertible {
    let description: String
}

private final class SecondItemRuntimeErrorWriteEngine: MessagesWriteEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    func sendMessage(conversationId: String, text: String?, filePath: String?, quotedMessageId: String?)
        async throws -> EngineSendOutcome {
        let count = lock.withLock { calls += 1; return calls }
        if count == 1 { return .verified(messageId: "verified-item-1") }
        throw CustomTextError(description: "transient database failure")
    }
    func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome { .acceptedWithoutId }
    func sendReadReceipt(conversationId: String) async throws {}
    func readObservation(conversationId: String) async throws -> ConversationReadObservation { .read }
    func newestIncomingMessages(conversationId: String, afterMessageId: String)
        async throws -> [SmithErrorMessagePreview] { [] }
    func matchingConversations(normalizedHandles: Set<String>)
        async throws -> [ParticipantConversationSnapshot] { [] }
    func dispose() async throws {}
}

struct MessagesSearchAndBatchEdgeTests {
    @Test func describeErrorPrefersCustomStringConvertibleOverOpaqueNSErrorBridge() {
        let err = CustomTextError(description: "Notify Anyway button not found")
        #expect(MessagesWriteShared.describeError(err) == "Notify Anyway button not found")
    }

    @Test func sinceFilterRecoversOlderMessageEditedAfterCutoffAndRejectsBareAtHandle() async throws {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let chatID = "iMessage;-;peer@example.invalid"
        let edited = EngineMessageSnapshot(
            id: "m-edited", rowId: 10, threadId: chatID,
            timestamp: now.addingTimeInterval(-600),
            editedTimestamp: now.addingTimeInterval(-60),
            senderHandle: "peer@example.invalid", isFromMe: false, text: "Updated after downtime"
        )
        let ext = MessagesReadService(
            engine: FixtureMessagesReadEngine(conversations: [.init(id: chatID)],
                                              messagesByConversation: [chatID: [edited]]),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            now: { now }
        )
        let out = try await ext.thread(.init(target: chatID, since: "5m"))
        let ids = out.results.flatMap(\.turns).flatMap(\.messages).map(\.id)
        #expect(ids == ["m-edited"])

        #expect(!MessagesHandle.looksLikeHandle("@"))
        #expect(!MessagesHandle.looksLikeHandle("user@localhost"))
        #expect(MessagesHandle.looksLikeHandle("user@example.invalid"))
    }

    @Test func midBatchRuntimeErrorPreservesEarlierVerifiedReceipt() async throws {
        let chatID = "iMessage;-;peer@example.invalid"
        let svc = MessagesWriteService(
            writeEngine: SecondItemRuntimeErrorWriteEngine(),
            readEngine: FixtureMessagesReadEngine(conversations: [.init(id: chatID)]),
            isScreenLocked: { false }
        )
        let out = try await svc.send(.init(target: chatID, texts: ["First", "Second", "Third"]))
        #expect(out.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(out.results.map(\.status) == ["verified", "uncertain", "not_sent"])
        #expect(out.results[0].sentMessageId == "verified-item-1")
        #expect(out.results[1].retrySafe == false)
    }
}
