import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CobbleMail Bodies, Threads, Drafts, and Attachments Acceptance")
struct MailBodyAndAttachmentsAcceptanceTests {
    private static let personalID = "11111111-1111-4111-8111-111111111111"
    private static let workID = "22222222-2222-4222-8222-222222222222"
    private static let workToken = "cbl_mail_bodies_work_token_001"
    private static let bothToken = "cbl_mail_bodies_both_token_002"

    @Test("Get and read decode complete reversed-bucket .emlx, HTML fallback, and --wrap-untrusted fencing")
    func getAndReadCompleteBucketedEmlxAndWrapUntrusted() async throws {
        let fixture = try buildBodyFixture()
        defer { fixture.cleanup() }
        let harness = try await MailHostFixture.start(home: fixture.homeURL)
        defer { harness.stop() }

        let byRowID = try await harness.run(["mail", "get", "V10:142529"], scopeToken: Self.workToken)
        #expect(byRowID.exitCode == 0)
        let first = try #require(try decodeResults(byRowID.stdout).first)
        #expect(first["emailId"] as? String == "V10:142529")
        #expect(first["account"] as? String == "work")
        #expect(first["bodyDownloaded"] as? Bool == true)
        #expect(first["bodyState"] as? String == "complete")
        #expect(first["internetMessageId"] as? String == "work-complete-142529@example.org")
        #expect(first["summary"] == nil)
        #expect((first["body"] as? String)?.contains("Quarterly numbers attached.") == true)

        let summaryRun = try await harness.run(["mail", "get", "V10:142529", "--view", "summary"],
                                               scopeToken: Self.workToken)
        #expect(summaryRun.exitCode == 0 && summaryRun.stderr.isEmpty)
        let summary = try #require(try decodeResults(summaryRun.stdout).first)
        #expect(summary["summary"] as? String == "Quarterly numbers preview.")
        #expect(summary["internetMessageId"] == nil && summary["bodyDownloaded"] == nil && summary["body"] == nil)

        let byMessageID = try await harness.run(
            ["mail", "get", "work-complete-142529@example.org", "--wrap-untrusted"],
            scopeToken: Self.workToken
        )
        #expect(byMessageID.exitCode == 0)
        let wrapped = try #require(try decodeResults(byMessageID.stdout).first)
        let wrappedBody = wrapped["body"] as? String ?? ""
        #expect(wrappedBody.contains("Quarterly numbers attached."))
        #expect(wrappedBody != (first["body"] as? String))

        let htmlRead = try await harness.run(
            ["mail", "read", "--account", "work", "--wrap-untrusted", "subject:HTML"],
            scopeToken: Self.workToken
        )
        #expect(htmlRead.exitCode == 0)
        let htmlItem = try #require(try decodeResults(htmlRead.stdout).first)
        #expect(htmlItem["bodyDownloaded"] as? Bool == true)
        #expect(htmlItem["bodyState"] as? String == "complete")
        #expect((htmlItem["body"] as? String)?.contains("Rendered fallback paragraph") == true)
    }

    @Test("Partial .emlx, missing-file rows, threads, and drafts get report truthful bodyState and account isolation")
    func partialMissingThreadAndDraftsGet() async throws {
        let fixture = try buildBodyFixture()
        defer { fixture.cleanup() }
        let harness = try await MailHostFixture.start(home: fixture.homeURL)
        defer { harness.stop() }

        let partialRun = try await harness.run(["mail", "get", "V10:502"], scopeToken: Self.workToken)
        #expect(partialRun.exitCode == 0)
        let partialItem = try #require(try decodeResults(partialRun.stdout).first)
        #expect(partialItem["bodyDownloaded"] as? Bool == true)
        #expect(partialItem["bodyState"] as? String == "partialAttachments")
        #expect((partialItem["body"] as? String)?.contains("Partial body text is readable.") == true)

        let missingRun = try await harness.run(["mail", "get", "V10:503"], scopeToken: Self.workToken)
        #expect(missingRun.exitCode != 0)
        let missingErr = try decodeError(missingRun.stdout)
        #expect(missingErr["code"] as? String == "body_not_downloaded")
        let missingText = "\(missingErr["message"] as? String ?? "") \(missingErr["hint"] as? String ?? "")"
        #expect(missingText.contains("Mail.app") || missingText.lowercased().contains("provider-native mail connector"))

        let threadRun = try await harness.run(["mail", "thread", "701", "--wrap-untrusted"], scopeToken: Self.workToken)
        #expect(threadRun.exitCode == 0)
        let threadItems = try decodeResults(threadRun.stdout)
        #expect(threadItems.count == 2)
        let missingInThread = threadItems.first { $0["emailId"] as? String == "V10:503" }
        #expect(missingInThread?["bodyDownloaded"] as? Bool == false)
        #expect(missingInThread?["bodyState"] as? String == "bodyNotDownloaded")

        let draftRun = try await harness.run(
            ["mail", "drafts", "get", "personal-draft-601@example.com", "--account", "personal", "--wrap-untrusted"],
            scopeToken: Self.bothToken
        )
        #expect(draftRun.exitCode == 0)
        let draftItem = try #require(try decodeResults(draftRun.stdout).first)
        #expect(draftItem["account"] as? String == "personal")
        #expect((draftItem["body"] as? String)?.contains("Draft body before sending.") == true)

        let crossAccount = try await harness.run(["mail", "get", "V10:601"], scopeToken: Self.workToken)
        #expect(crossAccount.exitCode != 0)
    }

    @Test("Attachments save exports inline and cached parts, fails on uncached, and blocks unsafe destinations")
    func attachmentsSaveInlineCachedUncachedAndSafety() async throws {
        let fixture = try buildBodyFixture()
        defer { fixture.cleanup() }
        let harness = try await MailHostFixture.start(home: fixture.homeURL)
        defer { harness.stop() }

        let exportDir = fixture.homeURL.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)

        let inlineOut = exportDir.appendingPathComponent("inline.txt")
        let inlineSave = try await harness.run(
            ["mail", "attachments", "save", "V10:142529", "--out", inlineOut.path],
            scopeToken: Self.workToken
        )
        #expect(inlineSave.exitCode == 0)
        let receipt = try #require(try decodeResults(inlineSave.stdout).first)
        #expect(receipt["account"] as? String == "work" && receipt["emailId"] as? String == "V10:142529")
        #expect(try String(contentsOf: inlineOut, encoding: .utf8) == "INLINE-BYTES-142529")

        let cachedOut = exportDir.appendingPathComponent("cached-report.txt")
        let cachedSave = try await harness.run(
            ["mail", "attachments", "save", "V10:502", "--name", "report.txt", "--out", cachedOut.path],
            scopeToken: Self.workToken
        )
        #expect(cachedSave.exitCode == 0)
        #expect(try String(contentsOf: cachedOut, encoding: .utf8) == "CACHED-PARTIAL-REPORT")

        let uncachedOut = exportDir.appendingPathComponent("missing.pdf")
        let uncachedSave = try await harness.run(
            ["mail", "attachments", "save", "V10:502", "--name", "uncached.pdf", "--out", uncachedOut.path],
            scopeToken: Self.workToken
        )
        #expect(uncachedSave.exitCode != 0)
        let err = try decodeError(uncachedSave.stdout)
        #expect(err["code"] as? String == "attachment_not_downloaded")
        let errText = "\(err["message"] as? String ?? "") \(err["hint"] as? String ?? "")"
        #expect(errText.contains("Mail.app") || errText.lowercased().contains("provider-native mail connector"))

        let protectedOut = fixture.mailRootURL.appendingPathComponent("forbidden.txt")
        let protectedSave = try await harness.run(
            ["mail", "attachments", "save", "V10:142529", "--out", protectedOut.path],
            scopeToken: Self.workToken
        )
        #expect(protectedSave.exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: protectedOut.path))

        let outsideTarget = exportDir.appendingPathComponent("real-target.txt")
        let symlinkPath = exportDir.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: symlinkPath, withDestinationURL: outsideTarget)
        let symlinkSave = try await harness.run(
            ["mail", "attachments", "save", "V10:142529", "--out", symlinkPath.path],
            scopeToken: Self.workToken
        )
        #expect(symlinkSave.exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: outsideTarget.path))
    }
}

private extension MailBodyAndAttachmentsAcceptanceTests {
    func buildBodyFixture() throws -> MailV10FixtureBuilder {
        let fixture = try MailV10FixtureBuilder(prefix: "cbl-body")
        try fixture.addAccount(id: Self.personalID, name: "Personal", username: "alex.home@example.com",
                               emailAddress: "alex.home@example.com")
        try fixture.addAccount(id: Self.workID, name: "Work", username: "alex.work@example.org",
                               emailAddress: "alex.work@example.org")
        let pDrafts = try fixture.addMailbox(accountID: Self.personalID, path: "Drafts")
        let wInbox = try fixture.addMailbox(accountID: Self.workID, path: "INBOX")
        try seedBodyEmails(in: fixture, pDrafts: pDrafts, wInbox: wInbox)

        try fixture.writeConfig([
            "mail": [
                "accounts": [
                    "personal": ["accountId": Self.personalID, "addresses": ["alex.home@example.com"]],
                    "work": ["accountId": Self.workID, "addresses": ["alex.work@example.org"]]
                ]
            ]
        ])
        try fixture.writeScopes([
            "work-reader": (Self.workToken, ["mail": ScopeDomainRule(level: "r", accounts: ["work"])]),
            "both-reader": (Self.bothToken, ["mail": ScopeDomainRule(level: "r", accounts: ["personal", "work"])])
        ])
        return fixture
    }

    func seedBodyEmails(in fixture: MailV10FixtureBuilder, pDrafts: Int64, wInbox: Int64) throws {
        let base = Date(timeIntervalSince1970: 1_781_000_000)
        try fixture.addEmail(SyntheticEmailSpec(
            rowID: 142_529, subject: "Complete Bucketed Report",
            senderAddress: "finance@vendor.example", senderName: "Vendor Finance",
            toAddresses: [("alex.work@example.org", "Alex Work")], dateReceived: base, mailboxID: wInbox,
            read: false, conversationID: 701, internetMessageID: "work-complete-142529@example.org",
            summary: "Quarterly numbers preview.",
            plainBody: "Quarterly numbers attached.", htmlBody: "<p>Quarterly numbers attached.</p>",
            attachments: [SyntheticAttachment(name: "inline.txt", mimeType: "text/plain",
                                              data: Data("INLINE-BYTES-142529".utf8), cachedOnDisk: true)]
        ))
        try fixture.addEmail(SyntheticEmailSpec(
            rowID: 501, subject: "HTML Only Notice",
            senderAddress: "updates@vendor.example",
            toAddresses: [("alex.work@example.org", "Alex Work")],
            dateReceived: base.addingTimeInterval(300), mailboxID: wInbox, read: true, conversationID: 702,
            internetMessageID: "work-html-501@example.org",
            plainBody: nil, htmlBody: "<html><body><p>Rendered fallback paragraph</p></body></html>"
        ))
        try fixture.addEmail(SyntheticEmailSpec(
            rowID: 502, subject: "Partial With Attachments",
            senderAddress: "ops@vendor.example",
            toAddresses: [("alex.work@example.org", "Alex Work")],
            dateReceived: base.addingTimeInterval(600), mailboxID: wInbox, read: true, conversationID: 703,
            internetMessageID: "work-partial-502@example.org",
            plainBody: "Partial body text is readable.", partial: true,
            attachments: [
                SyntheticAttachment(name: "report.txt", mimeType: "text/plain",
                                    data: Data("CACHED-PARTIAL-REPORT".utf8), cachedOnDisk: true),
                SyntheticAttachment(name: "uncached.pdf", mimeType: "application/pdf",
                                    data: Data("NOT-ON-DISK".utf8), cachedOnDisk: false)
            ]
        ))
        try fixture.addEmail(SyntheticEmailSpec(
            rowID: 503, subject: "Re: Complete Bucketed Report",
            senderAddress: "alex.work@example.org",
            toAddresses: [("finance@vendor.example", "Vendor Finance")],
            dateReceived: base.addingTimeInterval(900), mailboxID: wInbox, read: true, conversationID: 701,
            internetMessageID: "work-missing-503@example.org",
            plainBody: "Never written to disk", writeEmlxFile: false
        ))
        try fixture.addEmail(SyntheticEmailSpec(
            rowID: 601, subject: "Personal Draft",
            senderAddress: "alex.home@example.com",
            toAddresses: [("casey@example.com", "Casey")],
            dateReceived: base.addingTimeInterval(1200), mailboxID: pDrafts, read: true, conversationID: 801,
            internetMessageID: "personal-draft-601@example.com",
            plainBody: "Draft body before sending."
        ))
    }
}
