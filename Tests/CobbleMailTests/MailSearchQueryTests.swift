import Foundation
import SmithCore
import Testing
@testable import CobbleMail

struct MailSearchQueryTests {
    @Test func parsesMetadataOperatorsAndQuotedValues() throws {
        let query = try MailSearchQuery(
            #"is:read is:flagged from:"Example Team" to:team@example.test subject:"Status Update" account:work"#)
        #expect(query.filters == [.read(true), .flagged, .from("Example Team"), .recipient("team@example.test"),
                                  .subject("Status Update")])
        #expect(query.accounts == ["work"])
    }

    @Test func acceptsMultiwordValuesAfterShellQuoteRemoval() throws {
        let query = try MailSearchQuery("from:Example Team subject:Status Update is:read")
        #expect(query.filters == [.from("Example Team"), .subject("Status Update"), .read(true)])
    }

    @Test func parsesUnixSecondsAndRelativeDays() throws {
        let query = try MailSearchQuery("after:1970-01-02 before:1970-01-03 newer_than:1d older_than:2d",
                                        now: Date(timeIntervalSince1970: 259_200))
        #expect(query.filters == [.after(86_400), .before(172_800), .after(172_800), .before(86_400)])
    }

    @Test func parsesMailboxAndFlagAliases() throws {
        let query = try MailSearchQuery("label:Inbox mailbox:Inbox is:unread is:starred has:attachment -in:trash")
        #expect(query.filters == [.mailbox("Inbox"), .mailbox("Inbox"), .read(false), .flagged, .attachment, .noTrash])
    }

    @Test(arguments: ["before:2026-02-30", "newer_than:bogus", "subject:", #"from:"unfinished"#])
    func rejectsInvalidValues(query: String) {
        #expect(throws: SmithError.self) { try MailSearchQuery(query) }
    }
}
