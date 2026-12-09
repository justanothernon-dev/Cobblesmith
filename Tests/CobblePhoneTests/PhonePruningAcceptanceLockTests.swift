import CobblePhone
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import SQLite3
import Testing

@Suite("Phone Pruning Acceptance Lock (S-11..S-12)")
struct PhonePruningAcceptanceLockTests {
    private static let baseDate = Date(timeIntervalSince1970: 1_796_572_800)

    @Test("S-11: Unique contact match excludes unrelated ZNAME rows and multi-match throws ambiguous_contact")
    func uniqueContactMatchExcludesUnrelatedZName() throws {
        let fixture = try CallsFixtureBuilder(prefix: "cbl-p11")
        defer { fixture.cleanup() }

        try fixture.insertCall(SyntheticCallSpec(
            uniqueID: "11111111-1111-4111-8111-111111111101",
            date: Self.baseDate,
            address: "+14155550101",
            remoteHandles: [("+14155550101", "+14155550101")]
        ))
        try fixture.insertCall(SyntheticCallSpec(
            uniqueID: "22222222-2222-4222-8222-222222222202",
            date: Self.baseDate.addingTimeInterval(60),
            address: "+14155550199",
            name: "Jordan Sample",
            remoteHandles: [("+14155550199", "+14155550199")]
        ))

        let contacts = FixtureContactStore(cards: [
            ContactCard(id: "c-jordan", displayName: "Jordan Sample", givenName: "Jordan", familyName: "Sample",
                        phoneHandles: ["+14155550101"]),
            ContactCard(id: "c-alex-1", displayName: "Alex One", givenName: "Alex", familyName: "One",
                        phoneHandles: ["+14155550111"]),
            ContactCard(id: "c-alex-2", displayName: "Alex Two", givenName: "Alex", familyName: "Two",
                        phoneHandles: ["+14155550112"])
        ])
        let service = CallsService(
            storeURL: fixture.databaseURL,
            environment: makePhoneTestEnvironment(),
            contactResolver: ContactResolver(store: contacts)
        )

        let matched = try service.list(CallsListFilter(contact: "Jordan Sample"))
        #expect(matched.results.map(\.id) == ["11111111-1111-4111-8111-111111111101"])

        let ambiguous = #expect(throws: SmithError.self) {
            _ = try service.list(CallsListFilter(contact: "Alex"))
        }
        #expect(ambiguous?.code == "ambiguous_contact" && ambiguous?.exitCode == .ambiguousTarget)
    }

    @Test("S-12: Stale stores emit storeModifiedAt instead of syncedAt and omit it when fresh")
    func storeModifiedAtReplacesSyncedAt() throws {
        let callsFixture = try CallsFixtureBuilder(prefix: "cbl-p12c")
        defer { callsFixture.cleanup() }
        try callsFixture.insertCall(SyntheticCallSpec(
            uniqueID: "33333333-3333-4333-8333-333333333301", date: Self.baseDate, address: "+14155550101"
        ))

        let freshCalls = try CallsService(
            storeURL: callsFixture.databaseURL, environment: makePhoneTestEnvironment(),
            contactResolver: ContactResolver(store: FixtureContactStore()), now: Date.init
        ).list()
        let freshJSON = try #require(
            try JSONSerialization.jsonObject(with: try SmithRenderer.renderList(freshCalls).stdout) as? [String: Any]
        )
        #expect(freshJSON["storeModifiedAt"] == nil && freshJSON["syncedAt"] == nil)

        let staleCalls = try CallsService(
            storeURL: callsFixture.databaseURL, environment: makePhoneTestEnvironment(),
            contactResolver: ContactResolver(store: FixtureContactStore()),
            now: { Date().addingTimeInterval(95_000) }
        ).list()
        let staleJSON = try #require(
            try JSONSerialization.jsonObject(with: try SmithRenderer.renderList(staleCalls).stdout) as? [String: Any]
        )
        #expect(staleJSON["storeModifiedAt"] is String && staleJSON["syncedAt"] == nil)
    }

    @Test("S-12: Voicemail store lacking ZISREAD serves list with unread nil and rejects --unread")
    func voicemailMissingZIsReadServesListAndRejectsUnreadFilter() throws {
        let home = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-p12v-\(UUID().uuidString.prefix(6))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let dataStore = VoicemailStorePaths.defaultDataStoreURL(homeDirectoryURL: home)
        let dbURL = VoicemailStorePaths.databaseURL(in: dataStore)
        try FileManager.default.createDirectory(at: dataStore, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        let conn = try #require(handle)
        defer { sqlite3_close(conn) }
        #expect(sqlite3_exec(conn, "PRAGMA journal_mode = WAL;", nil, nil, nil) == SQLITE_OK)
        let ddl = """
        CREATE TABLE ZSTOREDMESSAGE (
            Z_PK INTEGER PRIMARY KEY AUTOINCREMENT,
            ZRECORDUUID BLOB,
            ZFROM VARCHAR,
            ZDATECREATED TIMESTAMP,
            ZDURATION FLOAT,
            ZMAILBOXTYPE INTEGER,
            ZFILETYPE VARCHAR,
            ZDATEDELETED TIMESTAMP,
            ZTRANSCRIPT BLOB
        );
        INSERT INTO ZSTOREDMESSAGE (ZRECORDUUID, ZFROM, ZDATECREATED, ZDURATION, ZMAILBOXTYPE, ZFILETYPE)
        VALUES (X'11111111222243338444555555555555', '+14155550101', 818265600.0, 12.0, 0, 'amr');
        """
        #expect(sqlite3_exec(conn, ddl, nil, nil, nil) == SQLITE_OK)

        let service = VoicemailService(
            dataStoreURL: dataStore,
            environment: makePhoneTestEnvironment(),
            contactResolver: ContactResolver(store: FixtureContactStore())
        )
        let listed = try service.list()
        #expect(listed.results.count == 1)
        #expect(listed.results.first?.unread == nil)

        let unreadErr = #expect(throws: SmithError.self) {
            _ = try service.list(VoicemailListFilter(unreadOnly: true))
        }
        #expect(unreadErr?.code == "unsupported_filter" && unreadErr?.exitCode == .usageError)
    }
}
