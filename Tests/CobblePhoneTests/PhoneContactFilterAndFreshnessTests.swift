import CobblePhone
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

@Suite("Phone contact filtering, Call ID precedence, cursors, and store freshness")
struct PhoneContactFilterAndFreshnessTests {
    private static let baseDate = Date(timeIntervalSince1970: 1_796_572_800)

    private static let contacts = ContactResolver(store: FixtureContactStore(cards: [
        ContactCard(id: "c-jordan", displayName: "Jordan Sample", givenName: "Jordan", familyName: "Sample",
                    phoneHandles: ["+14155550101"]),
        ContactCard(id: "c-alex-1", displayName: "Alex One", givenName: "Alex", familyName: "One",
                    phoneHandles: ["+14155550111"]),
        ContactCard(id: "c-alex-2", displayName: "Alex Two", givenName: "Alex", familyName: "Two",
                    phoneHandles: ["+14155550112"])
    ]))

    @Test("A unique Contact Card filters Calls by its Handles only, including group participants")
    func uniqueCardFiltersCallsByHandlesOnly() throws {
        let fixture = try CallsFixtureBuilder(prefix: "cbl-flt")
        defer { fixture.cleanup() }
        try fixture.insertCall(.init(uniqueID: "DIRECT", date: Self.baseDate, address: "+14155550101"))
        try fixture.insertCall(.init(
            uniqueID: "GROUP", date: Self.baseDate.addingTimeInterval(10), address: "+14155550150",
            remoteHandles: [("+14155550150", "+14155550150"), ("+14155550101", "+14155550101")]
        ))
        try fixture.insertCall(.init(
            uniqueID: "CALLERID", date: Self.baseDate.addingTimeInterval(20), address: "+14155550199",
            name: "Jordan Sample"
        ))
        try fixture.insertCall(.init(
            uniqueID: "UNSAVED", date: Self.baseDate.addingTimeInterval(30), address: "+14155550198",
            name: "Riley Unsaved"
        ))
        let service = CallsService(storeURL: fixture.databaseURL, environment: makePhoneTestEnvironment(),
                                   contactResolver: Self.contacts)

        #expect(try service.list(CallsListFilter(contact: "Jordan Sample")).results.map(\.id) == ["GROUP", "DIRECT"])
        #expect(try service.list(CallsListFilter(contact: "Riley Unsaved")).results.map(\.id) == ["UNSAVED"])
        let ambiguous = #expect(throws: SmithError.self) {
            _ = try service.list(CallsListFilter(contact: "Alex"))
        }
        #expect(ambiguous?.code == "ambiguous_contact" && ambiguous?.exitCode == .ambiguousTarget)
    }

    @Test("A unique Contact Card filters Voicemails by its Handles only; unresolved names match the sender text")
    func uniqueCardFiltersVoicemailsByHandlesOnly() throws {
        let fixture = try VoicemailFixtureBuilder(prefix: "cbl-vflt")
        defer { fixture.cleanup() }
        let own = "11111111-1111-4111-8111-111111111111"
        let lookalike = "22222222-2222-4222-8222-222222222222"
        try fixture.insertVoicemail(.init(uuidString: own, sender: "+14155550101", dateCreated: Self.baseDate))
        try fixture.insertVoicemail(.init(
            uuidString: lookalike, sender: "Jordan Sample Offers",
            dateCreated: Self.baseDate.addingTimeInterval(10)
        ))
        let service = VoicemailService(dataStoreURL: fixture.dataStoreURL, environment: makePhoneTestEnvironment(),
                                       contactResolver: Self.contacts)

        #expect(try service.list(VoicemailListFilter(from: "Jordan Sample")).results.map(\.id) == [own])
        #expect(try service.list(VoicemailListFilter(from: "Sample Offers")).results.map(\.id) == [lookalike])
        let ambiguous = #expect(throws: SmithError.self) {
            _ = try service.list(VoicemailListFilter(from: "Alex"))
        }
        #expect(ambiguous?.code == "ambiguous_contact" && ambiguous?.exitCode == .ambiguousTarget)
    }

    @Test("calls get ranks exact stored ID, synthesized pk, trimmed, then case-folded matches")
    func callIDPrecedence() throws {
        let fixture = try CallsFixtureBuilder(prefix: "cbl-rank")
        defer { fixture.cleanup() }
        // Later rows are newer, so ordering alone would pick the wrong row at every rank.
        func insert(_ uniqueID: String?, _ duration: Double) throws -> Int64 {
            try fixture.insertCall(.init(
                uniqueID: uniqueID, date: Self.baseDate.addingTimeInterval(duration), duration: duration
            ))
        }
        _ = try insert("opaque", 1)
        _ = try insert(" opaque ", 2)
        _ = try insert("OPAQUE", 3)
        let blankPK = try insert(nil, 4)
        _ = try insert(" pk-\(blankPK) ", 5)
        _ = try insert(" Padded ", 6)
        _ = try insert("PADDED", 7)
        _ = try insert("MiXed", 8)
        _ = try insert("mIxED", 9)
        let service = CallsService(storeURL: fixture.databaseURL, environment: makePhoneTestEnvironment(),
                                   contactResolver: Self.contacts)
        func duration(_ id: String) throws -> Double? { try service.get(id: id).results.first?.durationSeconds }

        #expect(try duration("opaque") == 1)
        #expect(try duration("OPAQUE") == 3)
        #expect(try duration("pk-\(blankPK)") == 4)
        #expect(try duration("Padded") == 6)
        #expect(try duration("mixed") == 9)
    }

    @Test("PhoneCursor encodes the same unpadded base64url bytes as before and round-trips")
    func cursorBytesAreStable() throws {
        let cursor = PhoneCursor(rawTimestamp: 818_265_600.5, rowPK: 42)
        let token = "eyJ2IjoxLCJ0cyI6ODE4MjY1NjAwLjUsInBrIjo0Mn0"
        #expect(cursor.encode() == token)
        #expect(try PhoneCursor.decode(token) == cursor)
        #expect(throws: SmithError.self) { _ = try PhoneCursor.decode(token + "=") }
    }

    @Test("Calls and Voicemail report storeModifiedAt only when the store is older than 24 hours")
    func storeModifiedAtOnlyWhenStale() throws {
        let calls = try CallsFixtureBuilder(prefix: "cbl-freshc")
        defer { calls.cleanup() }
        try calls.insertCall(.init(uniqueID: "ONE", date: Self.baseDate))
        let voicemail = try VoicemailFixtureBuilder(prefix: "cbl-freshv")
        defer { voicemail.cleanup() }
        try voicemail.insertVoicemail(.init(dateCreated: Self.baseDate))

        for (offset, stale) in [(0.0, false), (95_000.0, true)] {
            let now: @Sendable () -> Date = { Date().addingTimeInterval(offset) }
            let callsPage = try CallsService(
                storeURL: calls.databaseURL, environment: makePhoneTestEnvironment(),
                contactResolver: Self.contacts, now: now
            ).list()
            let voicemailPage = try VoicemailService(
                dataStoreURL: voicemail.dataStoreURL, environment: makePhoneTestEnvironment(),
                contactResolver: Self.contacts, now: now
            ).list()
            #expect((callsPage.extras.storeModifiedAt != nil) == stale)
            #expect((voicemailPage.extras.storeModifiedAt != nil) == stale)
        }
    }

    @Test("A Voicemail store without ZISREAD serves list and get with unread absent and refuses --unread")
    func missingIsReadColumn() throws {
        let fixture = try VoicemailFixtureBuilder(prefix: "cbl-noread")
        defer { fixture.cleanup() }
        let id = "33333333-3333-4333-8333-333333333333"
        try fixture.insertVoicemail(.init(uuidString: id, dateCreated: Self.baseDate))
        try fixture.execute("ALTER TABLE ZSTOREDMESSAGE DROP COLUMN ZISREAD;")
        let service = VoicemailService(dataStoreURL: fixture.dataStoreURL, environment: makePhoneTestEnvironment(),
                                       contactResolver: Self.contacts)

        let listed = try service.list().results
        #expect(listed.map(\.id) == [id])
        #expect(listed.first?.unread == nil)
        let fetched = try service.get(id: id).results.first
        #expect(fetched?.id == id && fetched?.unread == nil)
        let refused = #expect(throws: SmithError.self) {
            _ = try service.list(VoicemailListFilter(unreadOnly: true))
        }
        #expect(refused?.code == "unsupported_filter" && refused?.exitCode == .usageError)
    }
}
