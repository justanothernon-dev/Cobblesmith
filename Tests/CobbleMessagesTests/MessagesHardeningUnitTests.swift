import Darwin
import Foundation
@testable import CobbleMessages
import PlatformSDK
import Testing

@Suite("Messages delivery readback")
struct MessagesHardeningUnitTests {
    private let chat = "any;-;alex@example.invalid"

    @Test(arguments: [nil, "root"] as [String?])
    func pendingReadbackSettles(link: String?) async throws {
        let expectation = SentMessageExpectation(conversation: chat, text: "Hello", file: nil, link: link)
        let result = try await expectation.readback(in: [
            .init(id: "sent", timestamp: 1, senderID: "self", text: "Hello",
                  sendStatus: .init(status: .pending, reason: "", ts: 1), isSender: true, linkedMessageID: link,
                  threadID: "SMS;-;Alex@example.invalid")
        ]) { id in
            #expect(id == "sent")
            return .init(id: id, timestamp: 1, senderID: "self", text: "Hello", isSender: true, linkedMessageID: link,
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
                      sendStatus: .init(status: .pending, reason: "", ts: 1), isSender: true,
                      threadID: reason == "conversation" ? "SMS;+;alex@example.invalid" : chat)
            ]) { _ in
                #expect(reason == "pending")
                return nil
            }
            #expect(result.mismatch?.contains(reason) == true)
        }
    }

    @Test func groupAndDirectAliases() {
        #expect(SentMessageExpectation.sameConversation("SMS;+;chat123", "any;+;chat123"))
        #expect(SentMessageExpectation.sameConversation("SMS;-;4155550199", "any;-;+14155550199"))
        #expect(SentMessageExpectation.sameConversation("iMessage;-;+14155550199", "any;-;4155550199"))
        #expect(!SentMessageExpectation.sameConversation("SMS;-;4155550199", "iMessage;-;+14155550199"))
        #expect(!SentMessageExpectation.sameConversation("SMS;+;chat123", "any;+;chat321"))
        #expect(!SentMessageExpectation.sameConversation("RCS;-;chat123", "any;-;chat123"))
    }

    @Test("The Beeper adapter, not the receipt model, translates the parked-window timeout")
    func parkedWindowHint() {
        let raw = "Timed out verifying parked Messages AX main window"
        let hint = LiveBeeperMessagesWriteEngine.userFacing("imessage sendMessage failed: \(raw)")
        #expect(hint.contains("full-screen Spaces"))
        #expect(hint.contains("cobble stop-host --restart-messages"))
        #expect(!hint.contains("--primary-instance"))
        #expect(WriteReceiptItem(status: "uncertain", hint: raw).hint == raw)
        #expect(LiveBeeperMessagesWriteEngine.userFacing("Other failure") == "Other failure")
    }

    @Test("Self sender is required and two Messages matching one file send are ambiguous")
    func senderAndFileAmbiguity() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("report-\(UUID().uuidString).txt")
        try Data("12345".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let attachment = PlatformSDK.Attachment(id: "a", type: .unknown, fileName: file.lastPathComponent, fileSize: 5)
        let sent = { (id: String) in
            PlatformSDK.Message(id: id, timestamp: 1, senderID: "self", attachments: [attachment], isSender: true,
                                threadID: self.chat)
        }
        let expectation = SentMessageExpectation(conversation: chat, text: nil, file: file.path, link: nil)
        let single = try await expectation.readback(in: [sent("one")]) { _ in nil }
        #expect(single.message?.id == "one" && single.mismatch == nil)
        let twin = try await expectation.readback(in: [sent("one"), sent("two")]) { _ in nil }
        #expect(twin.message?.id == "one" && twin.mismatch?.contains("ambiguous") == true)
        let foreign = SentMessageExpectation(conversation: chat, text: "Hi", file: nil, link: nil)
            .mismatch(.init(id: "x", timestamp: 1, senderID: "other", text: "Hi", threadID: chat))
        #expect(foreign?.contains("sender") == true)
    }
}
