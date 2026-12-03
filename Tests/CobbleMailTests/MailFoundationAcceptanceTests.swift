import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CobbleMail Foundation and Metadata Acceptance")
struct MailFoundationAcceptanceTests {
    private static let personalID = "11111111-1111-4111-8111-111111111111"
    private static let workID = "22222222-2222-4222-8222-222222222222"
    private static let workToken = "cbl_mail_work_only_token_001"
    private static let bothToken = "cbl_mail_both_accounts_token_002"
    private static let zeroAccountToken = "cbl_mail_zero_accounts_token_003"
    private static let contactsOnlyToken = "cbl_mail_no_mail_grant_token_004"

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Direct execution is refused for Mail and config direct true routes through Permission Host")
    func directExecutionRefusedAndConfigDirectIgnored() async throws {
        let fixture = try buildStandardFixture(configDirect: true)
        defer { fixture.cleanup() }
        let harness = try await MailHostHarness(homeURL: fixture.homeURL)
        try await harness.startHost()
        defer { Task { await harness.stopHost() } }

        let directRun = try await harness.run(["mail", "accounts", "--direct"], scopeToken: Self.workToken)
        #expect(directRun.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        let directErr = try decodeError(directRun.stdout)
        #expect(directErr["code"] as? String == "direct_not_allowed")

        let hostedRun = try await harness.run(["mail", "accounts"], scopeToken: Self.workToken)
        #expect(hostedRun.exitCode == 0)
        let results = try decodeResults(hostedRun.stdout)
        #expect(results.count == 1)
        #expect(results.first?["account"] as? String == "work")
    }

    @Test("Permission Host v2 Scope Tokens enforce mail:r, zero-account fail-closed, and strict SQL account isolation")
    func scopeTokenIsolationAndMultiAccountRules() async throws {
        let fixture = try buildStandardFixture()
        defer { fixture.cleanup() }
        let harness = try await MailHostHarness(homeURL: fixture.homeURL)
        try await harness.startHost()
        defer { Task { await harness.stopHost() } }

        let zeroAcct = try await harness.run(["mail", "accounts"], scopeToken: Self.zeroAccountToken)
        #expect(zeroAcct.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect((try decodeError(zeroAcct.stdout))["code"] as? String == "scope_denied")

        let noMailGrant = try await harness.run(["mail", "accounts"], scopeToken: Self.contactsOnlyToken)
        #expect(noMailGrant.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect((try decodeError(noMailGrant.stdout))["code"] as? String == "scope_denied")

        let crossAccountFlag = try await harness.run(
            ["mail", "search", "--account", "personal", "is:unread"],
            scopeToken: Self.workToken
        )
        #expect(crossAccountFlag.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect((try decodeError(crossAccountFlag.stdout))["code"] as? String == "scope_denied")

        let crossAccountQuery = try await harness.run(
            ["mail", "search", "account:personal is:unread"],
            scopeToken: Self.workToken
        )
        #expect(crossAccountQuery.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect((try decodeError(crossAccountQuery.stdout))["code"] as? String == "scope_denied")

        let multiNoFlag = try await harness.run(["mail", "search", "is:unread"], scopeToken: Self.bothToken)
        #expect(multiNoFlag.exitCode != 0)
        #expect((try decodeError(multiNoFlag.stdout))["code"] as? String == "account_required")

        let multiAll = try await harness.run(
            ["mail", "search", "--all-accounts", "is:unread"],
            scopeToken: Self.bothToken
        )
        #expect(multiAll.exitCode == 0)
        let accounts = Set(try decodeResults(multiAll.stdout).compactMap { $0["account"] as? String })
        #expect(accounts == Set(["personal", "work"]))
    }

    @Test("Mailboxes distinguish physical and label Mailboxes with trigger-maintained counts and accounts tagging")
    func mailboxesPhysicalVersusLabelAndSingleGet() async throws {
        let fixture = try buildStandardFixture()
        defer { fixture.cleanup() }
        let harness = try await MailHostHarness(homeURL: fixture.homeURL)
        try await harness.startHost()
        defer { Task { await harness.stopHost() } }

        let listRun = try await harness.run(["mail", "mailboxes"], scopeToken: Self.workToken)
        #expect(listRun.exitCode == 0)
        let items = try decodeResults(listRun.stdout)
        #expect(!items.isEmpty)
        #expect(items.allSatisfy { $0["account"] as? String == "work" })

        let inbox = items.first { ($0["path"] as? String)?.lowercased() == "inbox" }
        #expect(inbox?["kind"] as? String == "physical")
        #expect(inbox?["totalCount"] as? Int == 2)
        #expect(inbox?["unreadCount"] as? Int == 1)

        let labelBox = items.first { ($0["path"] as? String) == "Urgent" }
        #expect(labelBox?["kind"] as? String == "label")
        #expect(labelBox?["totalCount"] as? Int == 1)
        #expect(labelBox?["unreadCount"] as? Int == 1)

        let getRun = try await harness.run(["mail", "mailboxes", "get", "INBOX"], scopeToken: Self.workToken)
        #expect(getRun.exitCode == 0)
        let fetched = try decodeResults(getRun.stdout)
        #expect(fetched.count == 1)
        #expect(fetched.first?["kind"] as? String == "physical")
        #expect(fetched.first?["account"] as? String == "work")
    }

    @Test("Search supports all common operators, label joins, optional fields, and fail-fast unsupported operators")
    func searchOperatorsAndUnsupportedFailFast() async throws {
        let fixture = try buildStandardFixture()
        defer { fixture.cleanup() }
        let harness = try await MailHostHarness(homeURL: fixture.homeURL)
        try await harness.startHost()
        defer { Task { await harness.stopHost() } }

        let starred = try await harness.run(
            ["mail", "search", "--account", "work", "is:starred has:attachment label:Urgent"],
            scopeToken: Self.workToken
        )
        #expect(starred.exitCode == 0)
        let starredItems = try decodeResults(starred.stdout)
        #expect(starredItems.count == 1)
        #expect(starredItems.first?["subject"] as? String == "Quarterly Invoice")
        #expect((starredItems.first?["emailId"] as? String)?.hasPrefix("V10:") == true)
        #expect(starredItems.first?["internetMessageId"] as? String == "work-invoice-1@example.org")
        #expect(starredItems.first?["summary"] as? String == "Invoice summary text")
        #expect(starredItems.first?["account"] as? String == "work")

        let noTrash = try await harness.run(
            ["mail", "search", "--account", "personal", "--", "-in:trash", "after:2026-01-01"],
            scopeToken: Self.bothToken
        )
        #expect(noTrash.exitCode == 0)
        let personalItems = try decodeResults(noTrash.stdout)
        let personalSubjects = Set(personalItems.compactMap { $0["subject"] as? String })
        #expect(personalSubjects.contains("Dinner Plans"))
        #expect(!personalSubjects.contains("Old Deleted Note"))

        let missingGlobal = personalItems.first { $0["subject"] as? String == "Sparse Row" }
        #expect(missingGlobal != nil && missingGlobal?["internetMessageId"] == nil && missingGlobal?["summary"] == nil)

        let unsupported = try await harness.run(
            ["mail", "search", "--account", "work", "category:promotions"],
            scopeToken: Self.workToken
        )
        #expect(unsupported.exitCode == SmithExitCode.usageError.rawValue)
        let err = try decodeError(unsupported.stdout)
        #expect(err["code"] as? String == "unsupported_search_operator")
        let combinedText = "\(err["message"] as? String ?? "") \(err["hint"] as? String ?? "")".lowercased()
        #expect(combinedText.contains("provider-native mail connector"))
    }

    @Test("Threads and drafts list run from Envelope Index metadata without opening .emlx files")
    func threadsAndDraftsListWithoutEmlxFiles() async throws {
        let fixture = try buildStandardFixture()
        defer { fixture.cleanup() }
        let harness = try await MailHostHarness(homeURL: fixture.homeURL)
        try await harness.startHost()
        defer { Task { await harness.stopHost() } }

        let threadsRun = try await harness.run(["mail", "threads", "--account", "work"], scopeToken: Self.workToken)
        #expect(threadsRun.exitCode == 0)
        let threads = try decodeResults(threadsRun.stdout)
        #expect(!threads.isEmpty && threads.allSatisfy { $0["account"] as? String == "work" })
        let freshness = (try decodeMeta(threadsRun.stdout))["indexFreshness"] as? [String: Any]
        #expect(freshness?["storeVersion"] as? String == "V10")
        #expect(freshness?["latestTimestamp"] is String && freshness?["newestDateReceived"] is String)

        let draftsRun = try await harness.run(
            ["mail", "drafts", "list", "--account", "personal"],
            scopeToken: Self.bothToken
        )
        #expect(draftsRun.exitCode == 0)
        let drafts = try decodeResults(draftsRun.stdout)
        #expect(drafts.count == 1)
        #expect(drafts.first?["subject"] as? String == "Draft Note")
        #expect(drafts.first?["account"] as? String == "personal")
    }

    @Test("Missing -shm fails closed with mail_index_not_ready and doctor reports Mail readiness passively")
    func missingShmFailsClosedAndDoctorReportsPassively() async throws {
        let fixture = try buildStandardFixture()
        defer { fixture.cleanup() }
        let harness = try await MailHostHarness(homeURL: fixture.homeURL)
        try await harness.startHost()
        defer { Task { await harness.stopHost() } }

        let healthyDoctor = try await harness.run(["doctor"], scopeToken: nil)
        #expect(healthyDoctor.exitCode == 0)
        let mailDiag = (try decodeResults(healthyDoctor.stdout).first)?["mail"] as? [String: Any]
        #expect(mailDiag?["storeVersion"] as? String == "V10")
        #expect(mailDiag?["storePresent"] as? Bool == true && mailDiag?["walMode"] as? Bool == true)
        #expect(mailDiag?["shmPresent"] as? Bool == true)
        #expect((mailDiag?["indexFreshness"] as? [String: Any])?["newestDateReceived"] is String)

        fixture.simulateCleanMailShutdown()

        let notReady = try await harness.run(["mail", "accounts"], scopeToken: Self.workToken)
        #expect(notReady.exitCode != 0)
        let err = try decodeError(notReady.stdout)
        #expect(err["code"] as? String == "mail_index_not_ready" && err["retrySafe"] as? Bool == true)
        let text = "\(err["message"] as? String ?? "") \(err["remediation"] as? String ?? "")"
        #expect(text.contains("Mail.app"))

        let coldDoctor = try await harness.run(["doctor"], scopeToken: nil)
        #expect(coldDoctor.exitCode == 0)
        let coldDiag = (try decodeResults(coldDoctor.stdout).first)?["mail"] as? [String: Any]
        #expect(coldDiag?["shmPresent"] as? Bool == false)
    }

    @Test("Zero new SwiftPM packages added and MIT donor notices recorded in THIRD_PARTY_NOTICES.md")
    func zeroNewPackagesAndMitNotices() throws {
        let manifest = try String(contentsOf: repoRoot.appendingPathComponent("Package.swift"), encoding: .utf8)
        let packageCount = manifest.components(separatedBy: ".package(").count - 1
        #expect(packageCount == 7)

        let notices = try String(
            contentsOf: repoRoot.appendingPathComponent("THIRD_PARTY_NOTICES.md"),
            encoding: .utf8
        )
        #expect(notices.contains("mattt/Envelope"))
        #expect(notices.contains("mp-consulting/apple-mail-mcp"))
    }
}

private extension MailFoundationAcceptanceTests {
    func buildStandardFixture(configDirect: Bool = false) throws -> MailV10FixtureBuilder {
        let fixture = try MailV10FixtureBuilder()
        try fixture.addAccount(id: Self.personalID, name: "Personal Mail", username: "alex.home@example.com",
                               emailAddress: "alex.home@example.com")
        try fixture.addAccount(id: Self.workID, name: "Work Mail", username: "alex.work@example.org",
                               emailAddress: "alex.work@example.org")
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        try seedPersonalEmails(in: fixture, base: base)
        try seedWorkEmails(in: fixture, base: base)

        var config: [String: Any] = [
            "mail": [
                "accounts": [
                    "personal": ["accountId": Self.personalID, "addresses": ["alex.home@example.com"]],
                    "work": ["accountId": Self.workID, "addresses": ["alex.work@example.org"]]
                ]
            ]
        ]
        if configDirect { config["direct"] = true }
        try fixture.writeConfig(config)
        try fixture.writeScopes([
            "work-reader": (Self.workToken, ["mail": ScopeDomainRule(level: "r", accounts: ["work"])]),
            "both-reader": (Self.bothToken, ["mail": ScopeDomainRule(level: "r", accounts: ["personal", "work"])]),
            "zero-accounts": (Self.zeroAccountToken, ["mail": ScopeDomainRule(level: "r", accounts: nil)]),
            "contacts-only": (Self.contactsOnlyToken, ["contacts": ScopeDomainRule(level: "r")])
        ])
        return fixture
    }

    func seedPersonalEmails(in fixture: MailV10FixtureBuilder, base: Date) throws {
        let pInbox = try fixture.addMailbox(accountID: Self.personalID, path: "INBOX")
        let pDrafts = try fixture.addMailbox(accountID: Self.personalID, path: "Drafts")
        let pTrash = try fixture.addMailbox(accountID: Self.personalID, path: "Trash")
        try fixture.addEmail(SyntheticEmailSpec(
            subject: "Dinner Plans", senderAddress: "casey@example.com", senderName: "Casey River",
            toAddresses: [("alex.home@example.com", "Alex")], dateReceived: base, mailboxID: pInbox,
            read: false, conversationID: 201, internetMessageID: "p-dinner-1@example.com",
            summary: "Are we still on for Friday?", writeEmlxFile: false
        ))
        try fixture.addEmail(SyntheticEmailSpec(
            subject: "Sparse Row", senderAddress: "alerts@example.com",
            toAddresses: [("alex.home@example.com", nil)], dateReceived: base.addingTimeInterval(-3600),
            mailboxID: pInbox, read: true, conversationID: 202, internetMessageID: nil,
            includeGlobalData: false, summary: nil, writeEmlxFile: false
        ))
        try fixture.addEmail(SyntheticEmailSpec(
            subject: "Draft Note", senderAddress: "alex.home@example.com",
            toAddresses: [("casey@example.com", "Casey")], dateReceived: base.addingTimeInterval(-1800),
            mailboxID: pDrafts, read: true, conversationID: 203, internetMessageID: "p-draft-1@example.com",
            writeEmlxFile: false
        ))
        try fixture.addEmail(SyntheticEmailSpec(
            subject: "Old Deleted Note", senderAddress: "noreply@example.com",
            toAddresses: [("alex.home@example.com", nil)], dateReceived: base.addingTimeInterval(-7200),
            mailboxID: pTrash, read: true, conversationID: 204, internetMessageID: "p-trash-1@example.com",
            writeEmlxFile: false
        ))
    }

    func seedWorkEmails(in fixture: MailV10FixtureBuilder, base: Date) throws {
        let wInbox = try fixture.addMailbox(accountID: Self.workID, path: "INBOX")
        let wUrgent = try fixture.addMailbox(accountID: Self.workID, path: "Urgent", source: wInbox)
        try fixture.addEmail(SyntheticEmailSpec(
            subject: "Quarterly Invoice", senderAddress: "billing@vendor.example", senderName: "Vendor Billing",
            toAddresses: [("alex.work@example.org", "Alex Work")], dateReceived: base.addingTimeInterval(600),
            mailboxID: wInbox, labelMailboxIDs: [wUrgent], read: false, starred: true, conversationID: 301,
            internetMessageID: "work-invoice-1@example.org", summary: "Invoice summary text",
            writeEmlxFile: false,
            attachments: [SyntheticAttachment(name: "invoice.pdf", mimeType: "application/pdf",
                                              data: Data("PDF".utf8), cachedOnDisk: false)]
        ))
        try fixture.addEmail(SyntheticEmailSpec(
            subject: "Re: Quarterly Invoice", senderAddress: "alex.work@example.org",
            toAddresses: [("billing@vendor.example", "Vendor Billing")], dateReceived: base.addingTimeInterval(1200),
            mailboxID: wInbox, read: true, conversationID: 301, internetMessageID: "work-invoice-2@example.org",
            writeEmlxFile: false
        ))
    }

    func decodeMeta(_ stdout: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any]
        return try #require(obj?["meta"] as? [String: Any])
    }

    func decodeResults(_ stdout: String) throws -> [[String: Any]] {
        let obj = try JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any]
        return try #require(obj?["results"] as? [[String: Any]])
    }

    func decodeError(_ stdout: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any]
        return try #require(obj?["error"] as? [String: Any])
    }
}
