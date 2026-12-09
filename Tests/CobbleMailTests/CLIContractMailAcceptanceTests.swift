import Foundation
@testable import CobbleMail
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

@Suite("CLI Output Contract Mail Acceptance (S-03, S-08, S-09, S-14, S-15)")
struct CLIContractMailAcceptanceTests {
    private static let workID = "22222222-2222-4222-8222-222222222222"
    private static let workToken = "cbl_mail_contract_work_token_001"
    private static let testKeyHex = String(repeating: "ab", count: 32)

    @Test("S-03, S-09, S-14 & S-15: mail search summary/full, default limit 25, flat mail index, and >=45% budget")
    func mailSearchSummaryFullDefaultLimitFlatIndexAndBudget() async throws {
        let bundle = try Self.makeThirtyUnreadFixture()
        defer { bundle.fixture.cleanup() }
        let harness = try await MailHostFixture.start(home: bundle.fixture.homeURL, indexKey: Self.testKeyHex)
        defer { harness.stop() }

        for indexVerb in ["status", "sync", "rebuild"] {
            let out = try await harness.run(["mail", "index", indexVerb], scopeToken: Self.workToken)
            #expect(out.exitCode == 0 && out.stderr.isEmpty)
            let obj = try #require(try JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [String: Any])
            #expect(obj["meta"] == nil && obj["results"] == nil && obj["present"] is Bool)
        }

        let searchOut = try await harness.run(
            ["mail", "search", "--account", "work", "is:unread"], scopeToken: Self.workToken
        )
        #expect(searchOut.exitCode == 0 && searchOut.stderr.isEmpty)

        let searchRoot = try #require(
            try JSONSerialization.jsonObject(with: Data(searchOut.stdout.utf8)) as? [String: Any]
        )
        #expect(searchRoot["meta"] == nil)
        let rows = try #require(searchRoot["results"] as? [[String: Any]])
        #expect(rows.count == 25)
        #expect(rows.allSatisfy { $0["account"] as? String == "work" })

        let newest = try #require(rows.first)
        #expect(newest["internetMessageId"] == nil && newest["read"] == nil && newest["flagged"] == nil)
        #expect(newest["unread"] as? Bool == true)
        #expect((newest["sender"] as? [String: Any])?["name"] as? String == "Elena Vance")
        #expect((newest["sender"] as? [String: Any])?["displayName"] == nil)
        let clipped = try #require(newest["summary"] as? String)
        #expect(clipped.count <= 161 && clipped.hasSuffix("…"))
        #expect(newest["summaryTruncated"] as? Bool == true)

        let singleLimit = try await harness.run(
            ["mail", "search", "--account", "work", "--limit", "5", "is:unread"], scopeToken: Self.workToken
        )
        // Pre-cutover 5-unread response measured on this fixture: 3,972 bytes.
        #expect(singleLimit.stdout.utf8.count * 100 <= 3_972 * 55)

        let fullOut = try await harness.run(
            ["mail", "search", "--account", "work", "--limit", "1", "--view", "full", "is:unread"],
            scopeToken: Self.workToken
        )
        let fullRoot = try #require(try JSONSerialization.jsonObject(with: Data(fullOut.stdout.utf8)) as? [String: Any])
        let fullFirst = try #require((fullRoot["results"] as? [[String: Any]])?.first)
        #expect(fullFirst["internetMessageId"] is String)
        #expect((fullFirst["summary"] as? String)?.count ?? 0 > 200)
    }

    @Test("S-08: Mail stale-index threshold silent when <=3600s and emits syncedAt + warning when >3600s")
    func mailStaleIndexThresholdContract() throws {
        let bundle = try Self.makeThirtyUnreadFixture()
        defer { bundle.fixture.cleanup() }
        let modDate = (try? FileManager.default.attributesOfItem(atPath: bundle.index.url.path)[.modificationDate]
            as? Date) ?? Date()

        var freshReader = MailReader(
            config: bundle.config, rule: nil,
            resolver: ContactResolver(store: FixtureContactStore(cards: [])),
            now: { modDate.addingTimeInterval(1_800) }
        )
        freshReader.locate = { bundle.index }
        let freshRendered = try freshReader.read(
            .search(["is:unread"], limit: 2), account: "work", allAccounts: false, view: .summary
        ).render()
        #expect(freshRendered.exitCode == 0)
        let freshRoot = try #require(try JSONSerialization.jsonObject(with: freshRendered.stdout) as? [String: Any])
        #expect(freshRoot["syncedAt"] == nil && freshRoot["warnings"] == nil)

        var staleReader = MailReader(
            config: bundle.config, rule: nil,
            resolver: ContactResolver(store: FixtureContactStore(cards: [])),
            now: { modDate.addingTimeInterval(7_200) }
        )
        staleReader.locate = { bundle.index }
        let staleRendered = try staleReader.read(
            .search(["is:unread"], limit: 2), account: "work", allAccounts: false, view: .summary
        ).render()
        #expect(staleRendered.exitCode == 0)
        let staleRoot = try #require(try JSONSerialization.jsonObject(with: staleRendered.stdout) as? [String: Any])
        #expect(staleRoot["syncedAt"] is String && staleRoot["newestDateReceived"] is String)
        let warnings = try #require(staleRoot["warnings"] as? [String])
        #expect(warnings.contains { $0.hasPrefix("Mail index last updated at ") && $0.hasSuffix(" (>1h ago).") })
    }

    @Test("Mail unnamed sender, empty subject, and empty summary omit empty strings")
    func mailOmitsEmptyStringSentinels() throws {
        var mailItem = MailEmailItem(
            rowID: 1, accountID: "A1", mailboxPath: "INBOX", account: "Personal", emailId: "V10:1",
            subject: "", summary: "", dateReceived: nil, unread: true, flagged: nil,
            sender: MailParticipant(handle: "archive@example.test", displayName: "")
        )
        mailItem.selectSummary()
        let mailPage = MailReadResult.emails(SmithPage(extras: MailOutcomeExtras(), results: [mailItem]))
        let mailData = try mailPage.render().stdout
        let root = try #require(try JSONSerialization.jsonObject(with: mailData) as? [String: Any])
        let mailObj = try #require((root["results"] as? [[String: Any]])?.first)
        let senderObj = try #require(mailObj["sender"] as? [String: Any])
        #expect(senderObj["name"] == nil && mailObj["subject"] == nil && mailObj["summary"] == nil)
    }

    private struct MailBundle {
        let fixture: MailV10FixtureBuilder
        let config: SmithConfig
        let index: MailIndex
    }

    private static func makeThirtyUnreadFixture() throws -> MailBundle {
        let fixture = try MailV10FixtureBuilder(prefix: "cbl-mail-contract")
        try fixture.addAccount(id: workID, name: "Work", username: "owner@work.example")
        let inbox = try fixture.addMailbox(accountID: workID, path: "INBOX")
        let baseDate = Date(timeIntervalSince1970: 1_785_000_000)
        let longEmojiSummary = String(repeating: "Quarterly launch notes 👨‍👩‍👧‍👦 ", count: 35)

        for idx in 1...30 {
            try fixture.addEmail(SyntheticEmailSpec(
                rowID: Int64(400 + idx),
                subject: "Item \(idx)",
                senderAddress: "elena@harbour.example",
                senderName: "Elena Vance",
                toAddresses: [("owner@work.example", "Owner")],
                dateReceived: baseDate.addingTimeInterval(Double(idx * 60)),
                mailboxID: inbox,
                read: false,
                starred: false,
                conversationID: Int64(400 + idx),
                internetMessageID: "very-long-rfc-message-identifier-\(idx)-harbour@mail.example.org",
                summary: idx == 30 ? longEmojiSummary : "Short preview text for message \(idx).",
                plainBody: "Body text for item \(idx)."
            ))
        }
        let accountsObj = ["accounts": ["work": ["accountId": workID]]]
        let configData = try JSONSerialization.data(withJSONObject: ["mail": accountsObj])
        try configData.write(to: fixture.homeURL.appendingPathComponent(".config/cobble/config.json"))
        let config = SmithConfig(domainConfigs: ["mail": try JSONSerialization.data(withJSONObject: accountsObj)])

        let scopeStore = ScopeStore(url: fixture.homeURL.appendingPathComponent(".config/cobble/scopes.json"))
        try scopeStore.mutate { doc in
            doc.scopes["work-agent"] = ScopeEntry(
                tokenSha256: ScopeToken.sha256Hex(workToken),
                createdAt: "2026-12-01T00:00:00Z",
                domains: ["mail": ScopeDomainRule(level: "rw", accounts: ["work"])]
            )
        }
        return MailBundle(fixture: fixture, config: config, index: MailIndex(version: "V10", url: fixture.indexURL))
    }
}
