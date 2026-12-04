import Darwin
import Foundation
@testable import CobbleMessages
import Testing

@Suite("Messages delivery and host recovery")
struct MessagesHardeningUnitTests {
    private let chat = "any;-;alex@example.invalid"

    @Test(arguments: [nil, "root"] as [String?])
    func pendingReadbackSettles(link: String?) async throws {
        let expectation = SentMessageExpectation(conversation: chat, text: "Hello", file: nil, link: link)
        let result = try await expectation.readback(in: [
            .init(id: "sent", timestamp: 1, senderID: "self", text: "Hello",
                  sendStatus: .init(status: .pending, reason: "", ts: 1), linkedMessageID: link,
                  threadID: "SMS;-;Alex@example.invalid")
        ], runtime: FixtureSecondaryMessagesRuntime()) { id in
            #expect(id == "sent")
            return .init(id: id, timestamp: 1, senderID: "self", text: "Hello", linkedMessageID: link,
                         threadID: "iMessage;-;alex@example.invalid")
        }
        #expect(result.message?.id == "sent")
        #expect(result.mismatch == nil)
    }

    @Test func specificMismatch() async throws {
        for reason in ["pending", "conversation", "text", "attachment", "reply link"] {
            let expectation = SentMessageExpectation(conversation: chat, text: reason == "text" ? "Other" : nil,
                                                     file: reason == "attachment" ? "/tmp/report.txt" : nil,
                                                     link: reason == "reply link" ? "root" : nil)
            let result = try await expectation.readback(in: [
                .init(id: "sent", timestamp: 1, senderID: "self", text: "Hello",
                      sendStatus: .init(status: .pending, reason: "", ts: 1),
                      threadID: reason == "conversation" ? "SMS;+;alex@example.invalid" : chat)
            ], runtime: FixtureSecondaryMessagesRuntime()) { _ in
                #expect(reason == "pending")
                return nil
            }
            #expect(result.mismatch?.contains(reason) == true)
        }
    }

    @Test func groupAndDirectAliases() {
        #expect(SentMessageExpectation.sameConversation("SMS;+;chat123", "any;+;chat123"))
        #expect(SentMessageExpectation.sameConversation("SMS;-;4155550199", "iMessage;-;+14155550199"))
        #expect(!SentMessageExpectation.sameConversation("SMS;+;chat123", "any;+;chat321"))
        #expect(!SentMessageExpectation.sameConversation("RCS;-;chat123", "any;-;chat123"))
    }

    @Test func parkedWindowHint() throws {
        let receipt = WriteReceiptItem(status: "uncertain", hint: "Timed out verifying parked Messages AX main window")
        let hint = try #require(receipt.hint)
        #expect(hint.contains("full-screen Spaces"))
        #expect(hint.contains("cobble stop-host --restart-messages"))
        #expect(hint.contains("--primary-instance"))
    }

    private func temporaryHome() throws -> URL {
        let home = URL(fileURLWithPath: "/tmp/gwh-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    @Test func recoveryChecksEveryRecordedIdentity() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = SecondaryMessagesPaths(socketURL: home.appendingPathComponent("socket"),
                                   stateURL: home.appendingPathComponent("state"))
        let recorded = (101...104).map {
            SecondaryMessagesProcessIdentity(pid: $0, startTimeEpochSeconds: 10, isSecondaryMessagesInstance: true)
        }
        let runtime = FixtureSecondaryMessagesRuntime(processes: [
            recorded[0], recorded[1],
            .init(pid: 103, startTimeEpochSeconds: 10.1, isSecondaryMessagesInstance: true),
            .init(pid: 104, startTimeEpochSeconds: 10, isSecondaryMessagesInstance: false),
            .init(pid: 105, startTimeEpochSeconds: 10, isSecondaryMessagesInstance: true)
        ])
        try paths.record(secondaries: recorded, at: Date())
        try paths.recoverState(runtime: runtime)
        #expect(runtime.terminatedPIDs == [101, 102])
        #expect(try paths.readState()?.ownedProcesses.isEmpty == true)
    }
}
