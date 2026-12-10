import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

@Suite("HandleKeys and ContactQueryMatcher Unit Tests")
struct HandleKeysAndContactQueryMatcherTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeCard(
        id: String,
        displayName: String,
        givenName: String,
        familyName: String,
        phones: [String] = [],
        emails: [String] = []
    ) -> ContactCard {
        ContactCard(
            id: id,
            displayName: displayName,
            givenName: givenName,
            familyName: familyName,
            nickname: "",
            organizationName: "",
            phoneHandles: phones,
            emailHandles: emails
        )
    }

    @Test("S-07: HandleKeys expands US/Canadian NANP 10/11-digit variants while preventing non-NANP suffix collisions")
    func handleKeysNANPExpansionAndInternationalIsolation() {
        #expect(HandleKeys.looksLikeHandle("+1 (415) 555-0101") == true)
        #expect(HandleKeys.looksLikeHandle("415-555-0101") == true)
        #expect(HandleKeys.looksLikeHandle("sample.caller@example.com") == true)
        #expect(HandleKeys.looksLikeHandle("Sample Caller") == false)

        let expectedNANP: Set<String> = ["+14155550101", "14155550101", "4155550101"]
        #expect(Set(HandleKeys.keys("+14155550101")) == expectedNANP)
        #expect(Set(HandleKeys.keys("1 (415) 555-0101")) == expectedNANP)
        #expect(Set(HandleKeys.keys("(415) 555-0101")) == expectedNANP)

        let ukKeys = HandleKeys.keys("+44 415 555 0101")
        #expect(ukKeys == ["+444155550101"])
        #expect(!ukKeys.contains("4155550101"))

        #expect(HandleKeys.keys("  Caller@Example.COM ") == ["caller@example.com"])
    }

    @Test("S-07: ContactQueryMatcher expands single Contact Cards and skips enumeration on direct Handles")
    func contactQueryMatcherDirectAndSingleMatch() throws {
        let jordan = makeCard(
            id: "card-1",
            displayName: "Jordan Example",
            givenName: "Jordan",
            familyName: "Example",
            phones: ["(415) 555-0101"],
            emails: ["Jordan@Example.com"]
        )
        let store = FixtureContactStore(status: .granted, cards: [jordan])
        let matcher = ContactQueryMatcher(resolver: ContactResolver(store: store))

        let directPhone = try matcher.match("+1 (415) 555-0199", channel: .phoneOrEmail)
        #expect(directPhone.matchedDirectHandle == true)
        #expect(Set(directPhone.handleKeys) == Set(["+14155550199", "14155550199", "4155550199"]))
        #expect(store.enumerateCallCount == 0)

        let jordanBoth = try matcher.match("Jordan Example", channel: .phoneOrEmail)
        #expect(jordanBoth.matchedDirectHandle == false)
        #expect(jordanBoth.handleKeys.contains("+14155550101"))
        #expect(jordanBoth.handleKeys.contains("4155550101"))
        #expect(jordanBoth.handleKeys.contains("jordan@example.com"))
        #expect(jordanBoth.fallbackNameOrHandleQuery == "Jordan Example")

        let jordanEmailOnly = try matcher.match("Jordan Example", channel: .email)
        #expect(jordanEmailOnly.handleKeys == ["jordan@example.com"])
    }

    @Test("S-07: ContactQueryMatcher withholds candidates on ambiguous_contact, degrades passively, and migrates")
    func contactQueryMatcherAmbiguousDeniedAndDomainMigration() throws {
        let alexOne = makeCard(
            id: "card-2", displayName: "Alex Alpha", givenName: "Alex", familyName: "Alpha",
            phones: ["+14155550102"], emails: ["alex.alpha@example.com"]
        )
        let alexTwo = makeCard(
            id: "card-3", displayName: "Alex Beta", givenName: "Alex", familyName: "Beta",
            phones: ["+14155550103"], emails: ["alex.beta@example.com"]
        )
        let store = FixtureContactStore(status: .granted, cards: [alexOne, alexTwo])
        let matcher = ContactQueryMatcher(resolver: ContactResolver(store: store))

        do {
            _ = try matcher.match("Alex", channel: .phoneOrEmail)
            Issue.record("Expected ambiguous_contact when multiple Contact Cards match")
        } catch let error as SmithError {
            #expect(error.code == "ambiguous_contact")
            #expect(error.exitCode == .ambiguousTarget)
            #expect(error.candidates == nil || error.candidates?.isEmpty == true)
        }

        let unknownFallback = try matcher.match("No Such Person", channel: .phoneOrEmail)
        #expect(unknownFallback.handleKeys.isEmpty)
        #expect(unknownFallback.fallbackNameOrHandleQuery == "No Such Person")

        let deniedStore = FixtureContactStore(status: .denied, cards: [alexOne])
        let deniedMatcher = ContactQueryMatcher(resolver: ContactResolver(store: deniedStore))
        let deniedFallback = try deniedMatcher.match("Alex Alpha", channel: .phone)
        #expect(deniedFallback.handleKeys.isEmpty)
        #expect(deniedFallback.fallbackNameOrHandleQuery == "Alex Alpha")

        let messagesHandle = try String(
            contentsOf: repoRoot.appendingPathComponent(
                "Sources/CobbleMessages/Reads/SQLiteChatStore+ExtendedReads.swift"
            ),
            encoding: .utf8
        )
        let mailContacts = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/CobbleMail/MailContacts.swift"),
            encoding: .utf8
        )
        #expect(messagesHandle.contains("HandleKeys"))
        #expect(mailContacts.contains("ContactQueryMatcher"))
    }

    @Test("S-13: A foreign Contact Card expands only to its exact E.164 key, never a 10-digit suffix")
    func contactQueryMatcherKeepsForeignCardsOffDomesticSuffixes() throws {
        let overseas = makeCard(
            id: "card-4", displayName: "Robin Overseas", givenName: "Robin", familyName: "Overseas",
            phones: ["+44 20 7946 0123"]
        )
        let domestic = makeCard(
            id: "card-5", displayName: "Sam Domestic", givenName: "Sam", familyName: "Domestic",
            phones: ["(415) 555-0142"]
        )
        let store = FixtureContactStore(status: .granted, cards: [overseas, domestic])
        let matcher = ContactQueryMatcher(resolver: ContactResolver(store: store))

        let foreign = try matcher.match("Robin Overseas", channel: .phone)
        #expect(foreign.handleKeys == ["+442079460123"])
        #expect(!foreign.handleKeys.contains("2079460123"))

        let local = try matcher.match("Sam Domestic", channel: .phone)
        #expect(Set(local.handleKeys) == ["+14155550142", "14155550142", "4155550142"])
    }
}
