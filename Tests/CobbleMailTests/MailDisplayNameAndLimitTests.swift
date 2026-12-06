import SmithTestSupport
@testable import CobbleMail
import Foundation
import SmithCore
import SmithIdentity
import Testing

@Suite("Mail participant display-name matching and search --limit")
struct MailDisplayNameAndLimitTests {
    private static let accountID = "44444444-4444-4444-8444-444444444444"

    private struct FixtureBundle {
        let fixture: MailV10FixtureBuilder
        let config: SmithConfig
        let index: MailIndex
    }

    private func makeFixture() throws -> FixtureBundle {
        let fixture = try MailV10FixtureBuilder(prefix: "cbl-display-limit")
        try fixture.addAccount(id: Self.accountID, name: "Personal", username: "owner@example.org")
        let inbox = try fixture.addMailbox(accountID: Self.accountID, path: "INBOX")
        try fixture.addEmail(SyntheticEmailSpec(
            rowID: 101, subject: "Harbour Update", senderAddress: "vance@harbour.example",
            senderName: "Elena Vance", toAddresses: [("owner@example.org", "Owner")],
            dateReceived: Date(timeIntervalSince1970: 1_782_000_100), mailboxID: inbox,
            conversationID: 101, internetMessageID: "harbour-101@example.org", plainBody: "First update."
        ))
        try fixture.addEmail(SyntheticEmailSpec(
            rowID: 102, subject: "Follow-up", senderAddress: "vance@harbour.example",
            senderName: "Elena Vance", toAddresses: [("cole@pier.example", "Marcus Cole")],
            dateReceived: Date(timeIntervalSince1970: 1_782_000_200), mailboxID: inbox,
            conversationID: 102, internetMessageID: "harbour-102@example.org", plainBody: "Second update."
        ))
        try fixture.addEmail(SyntheticEmailSpec(
            rowID: 103, subject: "Other Sender", senderAddress: "billing@studio.example",
            senderName: "Studio Desk", toAddresses: [("owner@example.org", "Owner")],
            dateReceived: Date(timeIntervalSince1970: 1_782_000_300), mailboxID: inbox,
            conversationID: 103, internetMessageID: "studio-103@example.org", plainBody: "Unrelated."
        ))
        let accounts = ["accounts": ["personal": ["accountId": Self.accountID]]]
        let config = SmithConfig(domainConfigs: ["mail": try JSONSerialization.data(withJSONObject: accounts)])
        return FixtureBundle(fixture: fixture, config: config, index: MailIndex(version: "V10", url: fixture.indexURL))
    }

    @Test("from: and to: match Mail display names and address substrings without a Contact Card")
    func matchesDisplayNameAndAddressWithoutContactCard() throws {
        let env = try makeFixture()
        defer { env.fixture.cleanup() }
        var reader = MailReader(config: env.config, rule: nil,
                                resolver: ContactResolver(store: FixtureContactStore(cards: [])))
        reader.locate = { env.index }

        guard case let .emails(fromName) = try reader.read(.search("from:Elena"), account: "personal",
                                                              allAccounts: false) else {
            Issue.record("Expected email results")
            return
        }
        #expect(fromName.results.map(\.rowID) == [102, 101])

        guard case let .emails(fromDomain) = try reader.read(.search("from:harbour.example"), account: "personal",
                                                                allAccounts: false) else {
            Issue.record("Expected email results")
            return
        }
        #expect(fromDomain.results.map(\.rowID) == [102, 101])

        guard case let .emails(toName) = try reader.read(.search("to:Marcus"), account: "personal",
                                                            allAccounts: false) else {
            Issue.record("Expected email results")
            return
        }
        #expect(toName.results.map(\.rowID) == [102])
    }

    @Test("from: display-name fallback works even when Contacts access is denied")
    func displayNameWorksWhenContactsDenied() throws {
        let env = try makeFixture()
        defer { env.fixture.cleanup() }
        var reader = MailReader(config: env.config, rule: nil,
                                resolver: ContactResolver(store: FixtureContactStore(status: .denied)))
        reader.locate = { env.index }

        guard case let .emails(matches) = try reader.read(.search("from:Elena"), account: "personal",
                                                             allAccounts: false) else {
            Issue.record("Expected email results")
            return
        }
        #expect(matches.results.map(\.rowID) == [102, 101])
    }

    @Test("from: still rejects ambiguous Contact Cards without guessing")
    func ambiguousContactsStillFailClosed() throws {
        let env = try makeFixture()
        defer { env.fixture.cleanup() }
        let cards = [
            ContactCard(id: "c1", displayName: "Elena Vance", emailHandles: ["elena1@example.test"]),
            ContactCard(id: "c2", displayName: "Elena Vance", emailHandles: ["elena2@example.test"])
        ]
        var reader = MailReader(config: env.config, rule: nil,
                                resolver: ContactResolver(store: FixtureContactStore(cards: cards)))
        reader.locate = { env.index }

        #expect(throws: SmithError.self) {
            _ = try reader.read(.search("from:Elena"), account: "personal", allAccounts: false)
        }
    }

    @Test("mail search --limit caps results newest-first and rejects non-positive limits")
    func searchSupportsLimit() throws {
        let env = try makeFixture()
        defer { env.fixture.cleanup() }
        var reader = MailReader(config: env.config, rule: nil,
                                resolver: ContactResolver(store: FixtureContactStore(cards: [])))
        reader.locate = { env.index }

        guard case let .emails(limited) = try reader.read(.search(["from:Elena"], limit: 1), account: "personal",
                                                             allAccounts: false) else {
            Issue.record("Expected email results")
            return
        }
        #expect(limited.results.map(\.rowID) == [102])

        #expect(throws: SmithError.self) {
            _ = try reader.read(.search(["from:Elena"], limit: 0), account: "personal", allAccounts: false)
        }
    }

    @Test("Mail search and threads cap at 25, respect --all, and reject invalid limits")
    func cliListLimits() async throws {
        let env = try makeFixture()
        defer { env.fixture.cleanup() }
        let inbox = try env.fixture.addMailbox(accountID: Self.accountID, path: "Archive")
        let date = Date(timeIntervalSince1970: 1_783_000_000)
        for number in 1...27 {
            try env.fixture.addEmail(SyntheticEmailSpec(
                subject: "Archive item \(number)", senderAddress: "archive@example.test", toAddresses: [],
                dateReceived: date.addingTimeInterval(Double(number)), mailboxID: inbox,
                conversationID: Int64(200 + number), writeEmlxFile: false
            ))
        }
        try env.fixture.writeConfig(["mail": ["accounts": ["personal": ["accountId": Self.accountID]]]])
        let harness = try await MailHostFixture.start(home: env.fixture.homeURL)
        defer { harness.stop() }

        for verb in ["search", "threads"] {
            let command = ["mail", verb, "--account", "personal"]
            let query = verb == "search" ? ["is:unread"] : []
            let capped = try await harness.run(command + query, scopeToken: nil)
            #expect(capped.exitCode == 0 && capped.stderr.isEmpty)
            let cappedItems = try decodeResults(capped.stdout)
            #expect(cappedItems.count == 25)

            let all = try await harness.run(command + ["--limit", "1", "--all"] + query, scopeToken: nil)
            #expect(all.exitCode == 0 && all.stderr.isEmpty)
            let allItems = try decodeResults(all.stdout)
            #expect(allItems.count == 30)
            if verb == "threads" {
                #expect(allItems.first?["threadId"] as? String == "227")
            } else {
                #expect(allItems.first?["subject"] as? String == "Archive item 27")
                #expect(allItems.first?["recipients"] == nil)
            }

            let invalid = try await harness.run(command + ["--limit", "0", "--all"] + query, scopeToken: nil)
            #expect(invalid.exitCode == SmithExitCode.usageError.rawValue)
            #expect((try decodeError(invalid.stdout))["message"] is String)
        }
    }

    @Test("The newest Email can keep the index fresh through exactly 3600 seconds")
    func freshnessUsesNewestEmailAtThreshold() throws {
        let env = try makeFixture()
        defer { env.fixture.cleanup() }
        let newest = Date(timeIntervalSince1970: 1_782_000_300)
        for suffix in ["", "-wal"] {
            try FileManager.default.setAttributes([.modificationDate: newest.addingTimeInterval(-600)],
                                                  ofItemAtPath: env.index.url.path + suffix)
        }
        var reader = MailReader(config: env.config, rule: nil,
                                resolver: ContactResolver(store: FixtureContactStore(cards: [])),
                                now: { newest.addingTimeInterval(3_600) })
        reader.locate = { env.index }
        let operation = MailOperation.search("subject:no-match")
        let fresh = try reader.read(operation, account: "personal", allAccounts: false).render()
        #expect(fresh.stdout == Data("{\"results\":[]}\n".utf8))

        reader.now = { newest.addingTimeInterval(3_601) }
        let stale = try reader.read(operation, account: "personal", allAccounts: false).render()
        let root = try decodeMailResponse(try #require(String(data: stale.stdout, encoding: .utf8)))
        #expect(stale.exitCode == 0 && stale.stderr.isEmpty)
        #expect(root["syncedAt"] as? String == newest.ISO8601Format())
        #expect(root["newestDateReceived"] as? String == newest.ISO8601Format())
        #expect(root["warnings"] as? [String] == ["Mail index last updated at \(newest.ISO8601Format()) (>1h ago)."])
    }
}
