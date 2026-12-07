import CobblePhone
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

@Suite("CobblePhone Call History SQLite Read, Scope, and Doctor Acceptance")
struct CallsSQLiteReadAcceptanceTests {
    private static let callsToken = "cbl_calls_read_only_token_001"
    private static let contactsOnlyToken = "cbl_contacts_only_token_002"
    private static let baseDate = Date(timeIntervalSince1970: 1_796_572_800) // 2026-12-06T16:00:00Z

    @Test("S-02: TestCLI enforces calls:r Scope Tokens, ignores config direct true, and refuses --direct")
    func cliScopeTokenAndDirectRefusal() async throws {
        let fixture = try CallsFixtureBuilder(prefix: "cbl-c2")
        defer { fixture.cleanup() }
        try fixture.writeConfig(["direct": true])
        try fixture.writeScopes([
            "calls-agent": (Self.callsToken, ["calls": ScopeDomainRule(level: "r")]),
            "contacts-agent": (Self.contactsOnlyToken, ["contacts": ScopeDomainRule(level: "r")])
        ])
        try fixture.insertCall(SyntheticCallSpec(
            uniqueID: "A1B2C3D4-E5F6-4789-ABCD-0123456789AB",
            date: Self.baseDate,
            hasMessage: 1,
            address: "+14155550101",
            remoteHandles: [("+14155550101", "+14155550101")]
        ))

        let host = try await fixture.startHost()
        defer { host.stop() }

        let directRun = try await host.run(["calls", "list", "--direct"], scopeToken: Self.callsToken)
        #expect(directRun.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        let directErr = try #require((try decodePhoneJSON(directRun.stdout))["error"] as? [String: Any])
        #expect(directErr["code"] as? String == "direct_not_allowed")

        let deniedRun = try await host.run(["calls", "list"], scopeToken: Self.contactsOnlyToken)
        #expect(deniedRun.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        let deniedErr = try #require((try decodePhoneJSON(deniedRun.stdout))["error"] as? [String: Any])
        #expect(deniedErr["code"] as? String == "scope_denied")

        let allowedRun = try await host.run(["calls", "list", "--before", "2026-12-06"], scopeToken: Self.callsToken)
        #expect(allowedRun.exitCode == 0)
        let items = try #require((try decodePhoneJSON(allowedRun.stdout))["results"] as? [[String: Any]])
        #expect(items.count == 1)
        #expect(items.first?["id"] as? String == "A1B2C3D4-E5F6-4789-ABCD-0123456789AB")
        #expect(items.first?["hasVoicemail"] as? Bool == true)
    }

    @Test("S-03 & S-04: Full Disk Access gate, missing -shm refusal, live WAL visibility, and 24h stale warning")
    func fullDiskAccessMissingShmLiveWALAndStaleness() throws {
        let fixture = try CallsFixtureBuilder(prefix: "cbl-c3")
        defer { fixture.cleanup() }
        try fixture.insertCall(
            SyntheticCallSpec(
                uniqueID: "11111111-1111-4111-8111-111111111111", date: Self.baseDate, address: "+14155550101"
            ),
            checkpointAfter: true
        )
        try fixture.insertCall(
            SyntheticCallSpec(
                uniqueID: "22222222-2222-4222-8222-222222222222",
                date: Self.baseDate.addingTimeInterval(60), read: 0, address: "+14155550102"
            ),
            checkpointAfter: false
        )

        verifyFullDiskAccessRefusals(at: fixture.databaseURL)

        let resolver = ContactResolver(store: makeContactStore())
        let freshService = CallsService(
            storeURL: fixture.databaseURL, environment: makePhoneTestEnvironment(),
            contactResolver: resolver, now: Date.init
        )
        let freshPage = try freshService.list()
        #expect(freshPage.results.map(\.id) == [
            "22222222-2222-4222-8222-222222222222", "11111111-1111-4111-8111-111111111111"
        ])
        #expect(freshPage.extras.syncedAt == nil && freshPage.outcome.warnings == nil)

        let staleService = CallsService(
            storeURL: fixture.databaseURL, environment: makePhoneTestEnvironment(),
            contactResolver: resolver, now: { Date().addingTimeInterval(90_000) }
        )
        let stalePage = try staleService.list()
        #expect(stalePage.extras.syncedAt != nil)
        #expect(stalePage.outcome.warnings?.first?.contains(">24h ago") == true)

        try verifyMissingShmFailsClosed(from: fixture.databaseURL)
    }

    @Test("S-05: Dynamic Z_7/Z_9 join discovery, BLOB ZADDRESS, live macOS 27 call types, and schema error guards")
    func dynamicJoinDiscoveryBlobAddressAndSchemaGuards() throws {
        let fixture = try CallsFixtureBuilder(
            prefix: "cbl-c5",
            joinTableName: "Z_7REMOTEPARTICIPANTHANDLES",
            joinCallColumn: "Z_7REMOTEPARTICIPANTCALLS",
            joinHandleColumn: "Z_9REMOTEPARTICIPANTHANDLES"
        )
        defer { fixture.cleanup() }
        try fixture.insertCall(SyntheticCallSpec(
            uniqueID: "33333333-3333-4333-8333-333333333333",
            date: Self.baseDate, duration: 185, originated: 0, answered: 1,
            callType: 8, callCategory: 2, serviceProvider: "com.apple.FaceTime",
            remoteHandles: [("+14155550101", "+14155550101"), ("taylor@example.test", "taylor@example.test")]
        ))
        try fixture.insertCall(SyntheticCallSpec(
            uniqueID: "44444444-4444-4444-8444-444444444444",
            date: Self.baseDate.addingTimeInterval(-60), callType: 999, serviceProvider: "com.example.voip",
            address: "(415) 555-0199", storeAddressAsBlob: true, name: "Carrier Directory",
            junkConfidence: 3, filteredOutReason: 6, blockedByExtensionName: "SpamShield", disconnectedCause: 41
        ))

        let service = CallsService(
            storeURL: fixture.databaseURL,
            environment: makePhoneTestEnvironment(),
            contactResolver: ContactResolver(store: makeContactStore())
        )
        let page = try service.list(CallsListFilter(view: .full))
        #expect(page.results.count == 2)
        let groupCall = try #require(page.results.first)
        #expect(groupCall.service == .facetime && groupCall.media == .video && groupCall.direction == .incoming)
        #expect(groupCall.participants.count == 2)
        #expect(groupCall.participants.compactMap(\.displayName).sorted() == ["Jordan Sample", "Taylor Group"])

        let filteredCall = page.results[1]
        #expect(filteredCall.service == .other && filteredCall.media == .unknown && filteredCall.direction == .missed)
        #expect(filteredCall.participants.first?.handle == "(415) 555-0199")
        #expect(filteredCall.participants.first?.displayName == "Carrier Directory")
        #expect(filteredCall.blockedByExtension == "SpamShield" && filteredCall.junkConfidence == 3)

        try verifySchemaErrorGuards()
    }

    @Test("S-06, S-07 & S-14: pk-<n> fallback, direct get, cursor paging, NANP matching, ambiguous_contact, and doctor")
    func idsPaginationContactMatchingAndPassiveDoctor() throws {
        let fixture = try CallsFixtureBuilder(prefix: "cbl-c6")
        defer { fixture.cleanup() }
        let pkRow = try fixture.insertCall(SyntheticCallSpec(
            uniqueID: nil, date: Self.baseDate, address: "4155550101"
        ))
        try fixture.insertCall(SyntheticCallSpec(
            uniqueID: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
            date: Self.baseDate.addingTimeInterval(30), originated: 1, callType: 16,
            serviceProvider: "com.apple.FaceTime", address: "+44 415 555 0101"
        ))
        try fixture.insertCall(SyntheticCallSpec(
            uniqueID: "BBBBBBBB-CCCC-4DDD-8EEE-FFFFFFFFFFFF",
            date: Self.baseDate.addingTimeInterval(60), address: "(415) 555-0101"
        ))

        let env = makePhoneTestEnvironment()
        let service = CallsService(
            storeURL: fixture.databaseURL,
            environment: env,
            contactResolver: ContactResolver(store: makeContactStore())
        )

        let firstPage = try service.list(CallsListFilter(limit: 2))
        #expect(firstPage.results.map(\.id) == [
            "BBBBBBBB-CCCC-4DDD-8EEE-FFFFFFFFFFFF", "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
        ])
        let token = try #require(firstPage.outcome.nextCursor)
        let secondPage = try service.list(CallsListFilter(limit: 2, cursor: try PhoneCursor.decode(token)))
        #expect(secondPage.results.map(\.id) == ["pk-\(pkRow)"])
        #expect(secondPage.outcome.nextCursor == nil)

        let nanpMatches = try service.list(CallsListFilter(contact: "+14155550101"))
        #expect(nanpMatches.results.count == 2)
        #expect(!nanpMatches.results.map(\.id).contains("AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"))

        #expect(try service.get(id: "pk-\(pkRow)").results.first?.id == "pk-\(pkRow)")
        #expect(try service.get(id: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee").results.count == 1)

        try verifyErrorAndDoctorAssertions(service: service, fixture: fixture, env: env)
    }
}

private extension CallsSQLiteReadAcceptanceTests {
    func makeContactStore(status: ContactsAccessStatus = .granted) -> FixtureContactStore {
        FixtureContactStore(status: status, cards: [
            ContactCard(
                id: "c-jordan", displayName: "Jordan Sample", givenName: "Jordan", familyName: "Sample",
                nickname: "", organizationName: "", phoneHandles: ["+1 (415) 555-0101"], emailHandles: []
            ),
            ContactCard(
                id: "c-taylor", displayName: "Taylor Group", givenName: "Taylor", familyName: "Group",
                nickname: "", organizationName: "", phoneHandles: ["+14155550102"],
                emailHandles: ["taylor@example.test"]
            ),
            ContactCard(
                id: "c-alex-1", displayName: "Alex One", givenName: "Alex", familyName: "One",
                nickname: "", organizationName: "", phoneHandles: ["+14155550111"], emailHandles: []
            ),
            ContactCard(
                id: "c-alex-2", displayName: "Alex Two", givenName: "Alex", familyName: "Two",
                nickname: "", organizationName: "", phoneHandles: ["+14155550112"], emailHandles: []
            )
        ])
    }

    func verifyFullDiskAccessRefusals(at databaseURL: URL) {
        for nonGranted in [TCCGrantState.denied, .restricted, .unknown] {
            let deniedService = CallsService(
                storeURL: databaseURL,
                environment: makePhoneTestEnvironment(fullDiskAccess: nonGranted),
                contactResolver: ContactResolver(store: makeContactStore())
            )
            do {
                _ = try deniedService.list()
                Issue.record("Expected full_disk_access_required for \(nonGranted.rawValue)")
            } catch let error as SmithError {
                #expect(error.code == "full_disk_access_required" && error.exitCode == .permissionOrGuardBlocked)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    func verifyMissingShmFailsClosed(from sourceDB: URL) throws {
        let noShmDir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-noshm-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: noShmDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: noShmDir) }
        let copyDB = noShmDir.appendingPathComponent("CallHistory.storedata")
        try FileManager.default.copyItem(at: sourceDB, to: copyDB)
        try FileManager.default.copyItem(atPath: sourceDB.path + "-wal", toPath: copyDB.path + "-wal")

        let noShmService = CallsService(
            storeURL: copyDB,
            environment: makePhoneTestEnvironment(),
            contactResolver: ContactResolver(store: makeContactStore())
        )
        do {
            _ = try noShmService.list()
            Issue.record("Expected calls_store_not_ready when -shm is absent")
        } catch let error as SmithError {
            #expect(error.code == "calls_store_not_ready" && error.retrySafe == true)
            #expect(error.exitCode == .runtimeOrUncertainFailure)
        }
    }

    func verifySchemaErrorGuards() throws {
        let minimal = try CallsFixtureBuilder(prefix: "cbl-min", includeOptionalColumns: false)
        defer { minimal.cleanup() }
        try minimal.insertCallWithoutOptionalColumns()
        let minimalService = CallsService(
            storeURL: minimal.databaseURL,
            environment: makePhoneTestEnvironment(),
            contactResolver: ContactResolver(store: makeContactStore())
        )
        #expect(try minimalService.list().results.count == 1)
        do {
            _ = try minimalService.list(CallsListFilter(unreadOnly: true))
            Issue.record("Expected unsupported_filter when ZREAD is absent")
        } catch let error as SmithError {
            #expect(error.code == "unsupported_filter" && error.exitCode == .usageError)
        }

        let broken = try CallsFixtureBuilder(prefix: "cbl-brk", includeServiceProviderColumn: false)
        defer { broken.cleanup() }
        let brokenService = CallsService(
            storeURL: broken.databaseURL,
            environment: makePhoneTestEnvironment(),
            contactResolver: ContactResolver(store: makeContactStore())
        )
        do {
            _ = try brokenService.list()
            Issue.record("Expected calls_schema_unsupported when ZSERVICE_PROVIDER is absent")
        } catch let error as SmithError {
            #expect(error.code == "calls_schema_unsupported" && error.retrySafe == false)
            #expect(error.exitCode == .runtimeOrUncertainFailure)
        }
    }

    func verifyErrorAndDoctorAssertions(
        service: CallsService, fixture: CallsFixtureBuilder, env: FixtureSystemEnvironment
    ) throws {
        do {
            _ = try service.get(id: "99999999-9999-4999-8999-999999999999")
            Issue.record("Expected call_not_found")
        } catch let error as SmithError {
            #expect(error.code == "call_not_found" && error.exitCode == .notFound)
        }
        do {
            _ = try service.list(CallsListFilter(limit: 201))
            Issue.record("Expected usage_error on limit > 200")
        } catch let error as SmithError {
            #expect(error.code == "usage_error" && error.exitCode == .usageError)
        }
        do {
            _ = try service.list(CallsListFilter(contact: "Alex"))
            Issue.record("Expected ambiguous_contact")
        } catch let error as SmithError {
            #expect(error.code == "ambiguous_contact" && error.exitCode == .ambiguousTarget)
            #expect(error.candidates == nil)
        }

        let deniedContactsService = CallsService(
            storeURL: fixture.databaseURL,
            environment: env,
            contactResolver: ContactResolver(store: makeContactStore(status: .denied))
        )
        #expect(try deniedContactsService.list().results.count == 3)

        let registry = DomainRegistry()
        CobbleCallsDomain.register(in: registry)
        let report = try DoctorService(environment: env, registry: registry)
            .evaluate(executionMode: .permissionHost, view: .summary)
        #expect(report.domainDiagnostics["calls"] != nil)
        #expect(env.requestContactsCallCount == 0 && env.requestAccessibilityCallCount == 0)
    }
}

private extension CallsFixtureBuilder {
    func insertCallWithoutOptionalColumns() throws {
        let cols = "ZUNIQUE_ID, ZDATE, ZDURATION, ZORIGINATED, ZANSWERED, ZADDRESS, ZSERVICE_PROVIDER"
        let vals = "'55555555-5555-4555-8555-555555555555', 818265600.0, 12.0, 0, 1, "
            + "'+14155550101', 'com.apple.Telephony'"
        try execute("INSERT INTO ZCALLRECORD (\(cols)) VALUES (\(vals));")
    }
}
