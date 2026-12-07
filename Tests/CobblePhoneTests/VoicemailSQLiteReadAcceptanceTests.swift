import CobblePhone
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

@Suite("CobblePhone Voicemail SQLite Read, Search, Transcript, Scope, and Doctor Acceptance")
struct VoicemailSQLiteReadAcceptanceTests {
    private static let callsOnlyToken = "cbl_calls_only_scope_token_101"
    private static let voicemailOnlyToken = "cbl_voicemail_only_scope_token_102"
    private static let baseDate = Date(timeIntervalSince1970: 1_796_572_800)
    private static let idOne = "11111111-2222-4333-8444-555555555555"
    private static let idTwo = "22222222-3333-4444-8555-666666666666"
    private static let idDeleted = "33333333-4444-4555-8666-777777777777"
    private static let idPurged = "44444444-5555-4666-8777-888888888888"

    @Test("S-02: TestCLI enforces cross-domain calls:r vs voicemail:r isolation and refuses --direct")
    func crossDomainScopeTokenIsolationAndDirectRefusal() async throws {
        let fixture = try VoicemailFixtureBuilder(prefix: "cbl-v2")
        defer { fixture.cleanup() }
        try fixture.writeScopes([
            "calls-only": (Self.callsOnlyToken, ["calls": ScopeDomainRule(level: "r")]),
            "vm-only": (Self.voicemailOnlyToken, ["voicemail": ScopeDomainRule(level: "r")])
        ])
        let transcript = try VoicemailArchiveFixtures.carrierArchive(text: "Hello & <welcome>")
        try fixture.insertVoicemail(SyntheticVoicemailSpec(
            uuidString: Self.idOne,
            dateCreated: Self.baseDate,
            transcriptBlob: transcript,
            audioBytes: Data([0x23, 0x21, 0x41, 0x4D, 0x52, 0x0A])
        ))

        let host = try await fixture.startHost()
        defer { host.stop() }

        let directRun = try await host.run(["voicemail", "list", "--direct"], scopeToken: Self.voicemailOnlyToken)
        #expect(directRun.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect((try decodeErrorPayload(directRun.stdout))["code"] as? String == "direct_not_allowed")

        let callsOnVM = try await host.run(["voicemail", "list"], scopeToken: Self.callsOnlyToken)
        #expect(callsOnVM.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect((try decodeErrorPayload(callsOnVM.stdout))["code"] as? String == "scope_denied")

        let vmOnCalls = try await host.run(["calls", "list"], scopeToken: Self.voicemailOnlyToken)
        #expect(vmOnCalls.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect((try decodeErrorPayload(vmOnCalls.stdout))["code"] as? String == "scope_denied")

        let fencedRun = try await host.run(
            ["voicemail", "transcript", Self.idOne.lowercased(), "--wrap-untrusted"],
            scopeToken: Self.voicemailOnlyToken
        )
        #expect(fencedRun.exitCode == 0)
        let results = try #require((try decodePhoneJSON(fencedRun.stdout))["results"] as? [[String: Any]])
        #expect(results.first?["source"] as? String == "apple_voicemail")
        let fencedText = try #require(results.first?["text"] as? String)
        #expect(fencedText.contains("<untrusted-voicemail-transcript>"))
        #expect(fencedText.contains("Hello &amp; &lt;welcome&gt;"))
    }

    @Test("S-03, S-04, S-08 & S-09: WAL, -shm, mailboxV2 -1 sentinel, tombstones, malformed UUIDs, and filter guards")
    func walTombstonesMailboxSentinelAndFailClosedFilters() throws {
        let fixture = try VoicemailFixtureBuilder(prefix: "cbl-v8")
        defer { fixture.cleanup() }
        try seedMailboxAndTombstoneRows(in: fixture)

        let service = makeService(for: fixture)
        let inbox = try service.list()
        #expect(inbox.results.map(\.id) == [Self.idTwo, Self.idOne])
        #expect(inbox.results[0].hasTranscript == false && inbox.results[0].hasAudio == false)
        #expect(inbox.results[1].hasTranscript == true && inbox.results[1].hasAudio == true)
        #expect(inbox.outcome.warnings?.contains { $0.contains("malformed ZRECORDUUID") } == true)

        let deletedBucket = try service.list(VoicemailListFilter(mailbox: .deleted))
        #expect(deletedBucket.results.map(\.id) == [Self.idDeleted])

        try verifyIDAndUnavailableErrors(on: service)
        try verifyFailClosedColumnGuards()
        try verifyMissingShmAndStaleStore(from: fixture)
    }

    @Test("S-10, S-11 & S-14: List skips archive decode, get fails soft, search resumes budgets, and doctor is passive")
    func transcriptFailSoftResumableBoundedSearchAndPassiveDoctor() throws {
        let fixture = try VoicemailFixtureBuilder(prefix: "cbl-v11")
        defer { fixture.cleanup() }
        let corruptID = "66666666-7777-4888-8999-AAAAAAAAAAAA"
        let olderMatchID = "77777777-8888-4999-8AAA-BBBBBBBBBBBB"
        try seedSearchAndFailSoftRows(in: fixture, corruptID: corruptID, olderMatchID: olderMatchID)

        let env = makePhoneTestEnvironment()
        let budgeted = VoicemailService(
            dataStoreURL: fixture.dataStoreURL,
            environment: env,
            contactResolver: ContactResolver(store: makeContactStore()),
            searchRowScanBudget: 2,
            searchTranscriptDecodeBudget: 2
        )

        // list --view full must never decode ZTRANSCRIPT blobs, so the corrupt archive row causes zero errors.
        let listed = try budgeted.list(VoicemailListFilter(view: .full))
        #expect(listed.results.count == 3)

        // get --view full on a corrupt archive omits transcript with a warning and exits 0.
        let softGet = try budgeted.get(id: corruptID, view: .full, wrapUntrusted: true)
        #expect(softGet.results.first?.transcript == nil)
        #expect(softGet.outcome.warnings?.first?.contains(corruptID) == true)

        // First search window scans 2 rows (corrupt + unrelated), yields results: [] with stoppedEarly + nextCursor.
        let pageOne = try budgeted.search(query: "appointment", wrapUntrusted: true)
        #expect(pageOne.results.isEmpty)
        #expect(pageOne.extras.stoppedEarly == true)
        #expect(pageOne.outcome.warnings?.contains { $0.contains("could not be decoded") } == true)
        let cursor = try PhoneCursor.decode(try #require(pageOne.outcome.nextCursor))

        // Resuming from nextCursor reaches olderMatchID with fenced snippet.
        let pageTwo = try budgeted.search(
            query: "appointment",
            filter: VoicemailListFilter(cursor: cursor),
            wrapUntrusted: true
        )
        #expect(pageTwo.results.map(\.id) == [olderMatchID])
        #expect(pageTwo.results.first?.transcriptSnippet?.contains("&lt;appointment&gt; &amp;") == true)

        let registry = DomainRegistry()
        CobbleVoicemailDomain.register(in: registry)
        let report = try DoctorService(environment: env, registry: registry)
            .evaluate(executionMode: .permissionHost, view: .summary)
        #expect(report.domainDiagnostics["voicemail"] != nil)
        #expect(env.requestContactsCallCount == 0 && env.requestAccessibilityCallCount == 0)
    }
}

private extension VoicemailSQLiteReadAcceptanceTests {
    func makeContactStore() -> FixtureContactStore {
        FixtureContactStore(status: .granted, cards: [
            ContactCard(
                id: "c-1", displayName: "Clinic Front Desk", givenName: "Clinic", familyName: "Desk",
                nickname: "", organizationName: "", phoneHandles: ["+14155550101"], emailHandles: []
            )
        ])
    }

    func makeService(
        for fixture: VoicemailFixtureBuilder,
        fullDiskAccess: TCCGrantState = .granted,
        now: @escaping @Sendable () -> Date = Date.init
    ) -> VoicemailService {
        VoicemailService(
            dataStoreURL: fixture.dataStoreURL,
            environment: makePhoneTestEnvironment(fullDiskAccess: fullDiskAccess),
            contactResolver: ContactResolver(store: makeContactStore()),
            now: now
        )
    }

    func decodeErrorPayload(_ stdout: String) throws -> [String: Any] {
        try #require((try decodePhoneJSON(stdout))["error"] as? [String: Any])
    }

    func seedSearchAndFailSoftRows(
        in fixture: VoicemailFixtureBuilder, corruptID: String, olderMatchID: String
    ) throws {
        try fixture.insertVoicemail(SyntheticVoicemailSpec(
            uuidString: corruptID,
            dateCreated: Self.baseDate.addingTimeInterval(120),
            transcriptBlob: Data("corrupt-archive-bytes".utf8)
        ))
        try fixture.insertVoicemail(SyntheticVoicemailSpec(
            uuidString: Self.idOne,
            dateCreated: Self.baseDate.addingTimeInterval(60),
            transcriptBlob: try VoicemailArchiveFixtures.carrierArchive(text: "Unrelated delivery update")
        ))
        try fixture.insertVoicemail(SyntheticVoicemailSpec(
            uuidString: olderMatchID,
            dateCreated: Self.baseDate,
            transcriptBlob: try VoicemailArchiveFixtures.faceTimeCaptionArrayArchive(
                segments: [("Confirm dentist <appointment> & time", 0.92)]
            )
        ))
    }

    func seedMailboxAndTombstoneRows(in fixture: VoicemailFixtureBuilder) throws {
        try fixture.insertVoicemail(
            SyntheticVoicemailSpec(
                uuidString: Self.idOne,
                dateCreated: Self.baseDate,
                mailboxType: 0,
                mailboxTypeV2: -1,
                transcriptBlob: try VoicemailArchiveFixtures.carrierArchive(text: "Checkpointed inbox message"),
                audioBytes: Data("AMR".utf8)
            ),
            checkpointAfter: true
        )
        // Uncheckpointed WAL row with ZTRANSCRIPT = NULL and empty ZTRANSCRIPTDATA = Data() (live macOS 27 pattern).
        try fixture.insertVoicemail(SyntheticVoicemailSpec(
            uuidString: Self.idTwo,
            dateCreated: Self.baseDate.addingTimeInterval(30),
            mailboxType: 0,
            mailboxTypeV2: -1,
            transcriptionStatus: 3,
            transcriptBlob: nil,
            transcriptDataBlob: Data()
        ))
        // Deleted Messages bucket (ZMAILBOXTYPE = 2, ZMAILBOXTYPEV2 = -1, ZDATEDELETED = NULL).
        try fixture.insertVoicemail(SyntheticVoicemailSpec(
            uuidString: Self.idDeleted,
            dateCreated: Self.baseDate.addingTimeInterval(10),
            mailboxType: 2,
            mailboxTypeV2: -1
        ))
        // Purged CloudKit tombstone (ZDATEDELETED IS NOT NULL): excluded everywhere.
        try fixture.insertVoicemail(SyntheticVoicemailSpec(
            uuidString: Self.idPurged,
            dateCreated: Self.baseDate.addingTimeInterval(20),
            dateDeleted: Self.baseDate.addingTimeInterval(40),
            mailboxType: 2,
            mailboxTypeV2: -1
        ))
        // Malformed 8-byte ZRECORDUUID row: skipped with warning.
        try fixture.insertVoicemail(SyntheticVoicemailSpec(
            uuidString: nil,
            rawUUIDBlob: Data([1, 2, 3, 4, 5, 6, 7, 8]),
            dateCreated: Self.baseDate.addingTimeInterval(5)
        ))
    }

    func verifyIDAndUnavailableErrors(on service: VoicemailService) throws {
        do {
            _ = try service.get(id: "not-a-valid-uuid", wrapUntrusted: false)
            Issue.record("Expected invalid_voicemail_id")
        } catch let error as SmithError {
            #expect(error.code == "invalid_voicemail_id" && error.exitCode == .usageError)
        }
        do {
            _ = try service.get(id: Self.idPurged, wrapUntrusted: false)
            Issue.record("Expected voicemail_not_found on purged tombstone")
        } catch let error as SmithError {
            #expect(error.code == "voicemail_not_found" && error.exitCode == .notFound)
        }
        do {
            _ = try service.transcript(id: Self.idTwo, wrapUntrusted: false)
            Issue.record("Expected transcript_unavailable when ZTRANSCRIPT is null and ZTRANSCRIPTDATA is empty")
        } catch let error as SmithError {
            #expect(error.code == "transcript_unavailable" && error.exitCode == .notFound)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    func verifyFailClosedColumnGuards() throws {
        let noMailbox = try VoicemailFixtureBuilder(
            prefix: "cbl-nomb", includeMailboxColumns: false, includeProviderAndTypeColumns: false
        )
        defer { noMailbox.cleanup() }
        try noMailbox.execute(
            "INSERT INTO ZSTOREDMESSAGE (ZRECORDUUID, ZFROM, ZDATECREATED, ZDURATION, ZISREAD, ZFILETYPE) "
                + "VALUES (X'11111111222243338444555555555555', '+14155550101', 818265600.0, 9.0, 0, 'amr');"
        )
        let service = makeService(for: noMailbox)
        do {
            _ = try service.list()
            Issue.record("Expected unsupported_filter when default inbox lacks mailbox column")
        } catch let error as SmithError {
            #expect(error.code == "unsupported_filter" && error.exitCode == .usageError)
        }
        let allItems = try service.list(VoicemailListFilter(mailbox: .all))
        #expect(allItems.results.first?.mailbox == .unknown)

        do {
            _ = try service.list(VoicemailListFilter(kind: .carrier, mailbox: .all))
            Issue.record("Expected unsupported_filter when --type lacks ZPROVIDER/ZMESSAGETYPE")
        } catch let error as SmithError {
            #expect(error.code == "unsupported_filter" && error.exitCode == .usageError)
        }
    }

    func verifyMissingShmAndStaleStore(from fixture: VoicemailFixtureBuilder) throws {
        let stale = try makeService(for: fixture, now: { Date().addingTimeInterval(95_000) }).list()
        #expect(stale.extras.syncedAt != nil && stale.outcome.warnings?.first?.contains(">24h ago") == true)

        let noShmDir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-vmnoshm-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: noShmDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: noShmDir) }
        let copyDB = VoicemailStorePaths.databaseURL(in: noShmDir)
        try FileManager.default.copyItem(at: fixture.databaseURL, to: copyDB)
        try FileManager.default.copyItem(atPath: fixture.databaseURL.path + "-wal", toPath: copyDB.path + "-wal")
        let noShmService = VoicemailService(
            dataStoreURL: noShmDir,
            environment: makePhoneTestEnvironment(),
            contactResolver: ContactResolver(store: makeContactStore())
        )
        do {
            _ = try noShmService.list()
            Issue.record("Expected voicemail_store_not_ready")
        } catch let error as SmithError {
            #expect(error.code == "voicemail_store_not_ready" && error.retrySafe == true)
        }
    }
}
