import CobblePhone
import Darwin
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

@Suite("CobblePhone Astra Review Fixes Coverage")
struct PhoneAstraReviewFixesTests {
    private static let baseDate = Date(timeIntervalSince1970: 1_796_572_800)

    @Test("Unique Contact Card does not leak unrelated address substrings, and denied FDA precedes ambiguous_contact")
    func uniqueContactFilterIsolationAndFDAPrecedence() throws {
        let contacts = ContactResolver(store: FixtureContactStore(status: .granted, cards: [
            ContactCard(id: "c-robin", displayName: "Robin North", givenName: "Robin", familyName: "North",
                        nickname: "", organizationName: "", phoneHandles: ["+14155550155"], emailHandles: []),
            ContactCard(id: "c-a1", displayName: "Alex One", givenName: "Alex", familyName: "One",
                        nickname: "", organizationName: "", phoneHandles: ["+14155550111"], emailHandles: []),
            ContactCard(id: "c-a2", displayName: "Alex Two", givenName: "Alex", familyName: "Two",
                        nickname: "", organizationName: "", phoneHandles: ["+14155550112"], emailHandles: [])
        ]))

        let calls = try CallsFixtureBuilder(prefix: "cbl-f3c")
        defer { calls.cleanup() }
        let robinID = "11111111-1111-4111-8111-111111111101"
        let unrelatedID = "11111111-1111-4111-8111-111111111102"
        try calls.insertCall(.init(uniqueID: robinID, date: Self.baseDate, address: "+14155550155"))
        try calls.insertCall(.init(uniqueID: unrelatedID, date: Self.baseDate.addingTimeInterval(10),
                                   address: "robin.other@example.test"))
        let callsService = CallsService(
            storeURL: calls.databaseURL, environment: makePhoneTestEnvironment(), contactResolver: contacts
        )
        #expect(try callsService.list(.init(contact: "Robin")).results.map(\.id) == [robinID])

        let deniedCalls = CallsService(
            storeURL: calls.databaseURL, environment: makePhoneTestEnvironment(fullDiskAccess: .denied),
            contactResolver: contacts
        )
        #expect(throws: SmithError.self) {
            do { _ = try deniedCalls.list(.init(contact: "Alex")) } catch let err as SmithError {
                #expect(err.code == "full_disk_access_required" && err.exitCode == .permissionOrGuardBlocked)
                throw err
            }
        }

        let store = try VoicemailFixtureBuilder(prefix: "cbl-f3v")
        defer { store.cleanup() }
        let vmRobin = "22222222-2222-4222-8222-222222222201"
        let vmOther = "22222222-2222-4222-8222-222222222202"
        try store.insertVoicemail(.init(uuidString: vmRobin, sender: "+14155550155", dateCreated: Self.baseDate))
        try store.insertVoicemail(.init(uuidString: vmOther, sender: "robin.other@example.test",
                                        dateCreated: Self.baseDate.addingTimeInterval(10)))
        let vmService = VoicemailService(
            dataStoreURL: store.dataStoreURL, environment: makePhoneTestEnvironment(), contactResolver: contacts
        )
        #expect(try vmService.list(.init(from: "Robin")).results.map(\.id) == [vmRobin])

        let deniedVM = VoicemailService(
            dataStoreURL: store.dataStoreURL, environment: makePhoneTestEnvironment(fullDiskAccess: .denied),
            contactResolver: contacts
        )
        do {
            _ = try deniedVM.search(query: "hi", filter: .init(from: "Alex"))
            Issue.record("Expected full_disk_access_required before ambiguous_contact")
        } catch let err as SmithError {
            #expect(err.code == "full_disk_access_required" && err.exitCode == .permissionOrGuardBlocked)
        }
    }

    @Test("Calls get round-trips mixed-case UUIDs, padded IDs, exact opaque case, and pages across NULL dates")
    func callsGetExactLookupAndLosslessNullDatePaging() throws {
        let calls = try CallsFixtureBuilder(prefix: "cbl-f5")
        defer { calls.cleanup() }
        try calls.insertCall(.init(uniqueID: "a1B2c3D4-e5F6-4789-aBcD-0123456789aB", date: Self.baseDate))
        try calls.insertCall(.init(uniqueID: "  padded-id  ", date: Self.baseDate.addingTimeInterval(10)))
        try calls.insertCall(.init(uniqueID: "opaque-a", date: Self.baseDate.addingTimeInterval(20), duration: 11))
        try calls.insertCall(.init(uniqueID: "OPAQUE-A", date: Self.baseDate.addingTimeInterval(30), duration: 22))
        let insertCols = "ZUNIQUE_ID, ZDATE, ZDURATION, ZORIGINATED, ZANSWERED, ZADDRESS, ZSERVICE_PROVIDER"
        try calls.execute(
            "INSERT INTO ZCALLRECORD (\(insertCols))"
                + " VALUES ('null-date-1', NULL, 5, 0, 1, '+14155550101', 'com.apple.Telephony');"
        )
        try calls.execute(
            "INSERT INTO ZCALLRECORD (\(insertCols))"
                + " VALUES ('null-date-2', NULL, 6, 0, 1, '+14155550102', 'com.apple.Telephony');"
        )

        let service = CallsService(storeURL: calls.databaseURL, environment: makePhoneTestEnvironment())
        #expect(try service.get(id: "A1B2C3D4-E5F6-4789-ABCD-0123456789AB").results.count == 1)
        #expect(try service.get(id: "padded-id").results.first?.id == "padded-id")
        #expect(try service.get(id: "opaque-a").results.first?.durationSeconds == 11)
        #expect(try service.get(id: "OPAQUE-A").results.first?.durationSeconds == 22)

        var seen: [String] = []
        var cursor: PhoneCursor?
        repeat {
            let page = try service.list(.init(limit: 2, cursor: cursor))
            seen += page.results.map(\.id)
            cursor = try page.outcome.nextCursor.map(PhoneCursor.decode)
        } while cursor != nil
        #expect(seen.count == 6)
        #expect(seen.contains("null-date-1") && seen.contains("null-date-2"))
    }

    @Test("Voicemail skips 16-byte TEXT UUIDs, pages across NULL dates, and ignores unused NaN confidence")
    func voicemailTextUUIDNullPagingAndMalformedTranscripts() throws {
        let store = try VoicemailFixtureBuilder(prefix: "cbl-f7")
        defer { store.cleanup() }
        let datedID = "33333333-3333-4333-8333-333333333301"
        let undatedID = "33333333-3333-4333-8333-333333333302"
        try store.insertVoicemail(.init(uuidString: datedID, dateCreated: Self.baseDate))
        try store.execute(
            "INSERT INTO ZSTOREDMESSAGE (ZRECORDUUID, ZFROM, ZDATECREATED, ZDURATION, ZISREAD, ZFILETYPE,"
                + " ZMAILBOXTYPE, ZMAILBOXTYPEV2) VALUES (X'33333333333343338333333333333302', '+14155550101',"
                + " NULL, 9, 0, 'amr', 0, -1);"
        )
        try store.execute(
            "INSERT INTO ZSTOREDMESSAGE (ZRECORDUUID, ZFROM, ZDATECREATED, ZDURATION, ZISREAD, ZFILETYPE,"
                + " ZMAILBOXTYPE, ZMAILBOXTYPEV2) VALUES ('1234567890123456', '+14155550102', 818265700.0,"
                + " 4, 0, 'amr', 0, -1);"
        )

        let service = VoicemailService(dataStoreURL: store.dataStoreURL, environment: makePhoneTestEnvironment())
        let first = try service.list(.init(limit: 2))
        #expect(first.outcome.warnings?.contains { $0.contains("malformed ZRECORDUUID") } == true)
        #expect(first.results.map(\.id) == [datedID])
        let next = try PhoneCursor.decode(try #require(first.outcome.nextCursor))
        let second = try service.list(.init(limit: 2, cursor: next))
        #expect(second.results.map(\.id) == [undatedID])

        try verifyMalformedAndNonFiniteTranscripts(in: store, service: service)
    }

    @Test("Group --direct exits 4, empty ZFILETYPE/symlink/IO errors map accurately, and cancellation cleans staging")
    func directGroupRefusalExportIOEmptyExtSymlinkAndCancelCleanup() async throws {
        let binary = try await TestCLI.buildIfMissing()
        for args in [["phone", "--direct"], ["phone", "calls", "--direct"], ["phone", "voicemail", "--direct"]] {
            let direct = try await TestCLI.run(binary, args)
            #expect(direct.exitCode == 4)
            #expect(direct.stdout.contains("\"code\":\"direct_not_allowed\""))
        }

        let store = try VoicemailFixtureBuilder(prefix: "cbl-f10")
        defer { store.cleanup() }
        let goodID = "44444444-4444-4444-8444-444444444401"
        let emptyExtID = "44444444-4444-4444-8444-444444444402"
        let symlinkPrefixID = "55444444-4444-4444-8444-444444444403"
        try store.insertVoicemail(.init(
            uuidString: goodID, dateCreated: Self.baseDate, fileType: "amr", audioBytes: Data("#!AMR\n".utf8)
        ))
        try store.insertVoicemail(.init(uuidString: emptyExtID, dateCreated: Self.baseDate, fileType: ""))
        try store.insertVoicemail(.init(
            uuidString: symlinkPrefixID, dateCreated: Self.baseDate, fileType: "amr", audioBytes: Data("#!AMR\n".utf8)
        ))
        let outsidePrefix = store.homeURL.appendingPathComponent("outside-55", isDirectory: true)
        let prefixDir = store.assetsURL.appendingPathComponent("55", isDirectory: true)
        try FileManager.default.moveItem(at: prefixDir, to: outsidePrefix)
        try FileManager.default.createSymbolicLink(at: prefixDir, withDestinationURL: outsidePrefix)

        let service = VoicemailService(dataStoreURL: store.dataStoreURL, environment: makePhoneTestEnvironment())
        let symlinkItem = try service.get(id: symlinkPrefixID).results.first
        #expect(symlinkItem?.hasAudio == false)

        let exporter = VoicemailAssetExporter(
            dataStoreURL: store.dataStoreURL, homeDirectoryURL: store.homeURL, environment: makePhoneTestEnvironment()
        )
        try verifyEmptyExtensionAndReadOnlyExport(exporter: exporter, store: store, goodID: goodID,
                                                  emptyExtID: emptyExtID)
        try await verifyCancelledStageCleansUpAndInvalidIDPrecedesML(binary: binary, store: store, goodID: goodID)
    }

    @Test("StagedVoicemail JSON encodes expected fields and skill forbids dropping filters")
    func stageReceiptAndSkillFilterRule() throws {
        let staged = StagedVoicemail(
            id: "A1B2C3D4-E5F6-4789-ABCD-0123456789AB",
            stagedPath: "/tmp/cobble-voicemail-stage-1/A1B2C3D4-E5F6-4789-ABCD-0123456789AB.amr",
            tempDir: "/tmp/cobble-voicemail-stage-1",
            fileType: "amr",
            mimeType: "audio/amr"
        )
        let data = try SmithRenderer.renderList(SmithPage(results: [staged])).stdout
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let first = try #require((root["results"] as? [[String: Any]])?.first)
        #expect(first["id"] as? String == staged.id && first["fileType"] as? String == "amr")
        #expect(first["mimeType"] as? String == "audio/amr")

        let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let skill = try String(contentsOf: repoRoot.appendingPathComponent("skills/phone/SKILL.md"), encoding: .utf8)
        #expect(!skill.contains("retry with `--mailbox all`"))
    }
}

private extension PhoneAstraReviewFixesTests {
    func verifyMalformedAndNonFiniteTranscripts(in store: VoicemailFixtureBuilder, service: VoicemailService) throws {
        let badSegXML = """
            <string>$null</string>
            <dict>
                <key>$class</key><dict><key>CF$UID</key><integer>2</integer></dict>
                <key>transcriptionString</key><dict><key>CF$UID</key><integer>0</integer></dict>
                <key>segments</key><dict><key>CF$UID</key><integer>3</integer></dict>
            </dict>
            <dict><key>$classname</key><string>VMVoicemailTranscript</string></dict>
            <dict><key>NS.objects</key><array><integer>999</integer></array></dict>
            """
        let badSegData = try Self.binaryArchive(badSegXML)
        #expect(throws: SmithError.self) {
            _ = try VoicemailTranscriptDecoder.decode(data: badSegData, id: "33333333-3333-4333-8333-333333333309")
        }

        let nanXML = """
            <string>$null</string>
            <dict>
                <key>$class</key><dict><key>CF$UID</key><integer>2</integer></dict>
                <key>transcriptionString</key><string>Hello</string>
                <key>confidence</key><real>nan</real>
                <key>segments</key><dict><key>CF$UID</key><integer>3</integer></dict>
            </dict>
            <dict><key>$classname</key><string>VMVoicemailTranscript</string></dict>
            <dict>
                <key>$class</key><dict><key>CF$UID</key><integer>5</integer></dict>
                <key>NS.objects</key>
                <array><dict><key>CF$UID</key><integer>4</integer></dict></array>
            </dict>
            <dict>
                <key>$class</key><dict><key>CF$UID</key><integer>6</integer></dict>
                <key>substring</key><string>Hello</string>
                <key>confidence</key><real>nan</real>
            </dict>
            <dict><key>$classname</key><string>NSArray</string></dict>
            <dict><key>$classname</key><string>VMVoicemailTranscriptSegment</string></dict>
            """
        let nanID = "33333333-3333-4333-8333-333333333308"
        let nanArchive = try Self.binaryArchive(nanXML)
        try store.insertVoicemail(.init(uuidString: nanID, dateCreated: Self.baseDate, transcriptBlob: nanArchive))
        let decodedNan = try VoicemailTranscriptDecoder.decode(data: nanArchive, id: nanID)
        #expect(decodedNan.text == "Hello")
        let cleanGet = try service.get(id: nanID)
        #expect(cleanGet.results.first?.transcript == "Hello")
        #expect(cleanGet.outcome.warnings == nil)
        _ = try SmithRenderer.renderList(cleanGet)

        let emptyText = try VoicemailArchiveFixtures.carrierArchive(text: "")
        #expect(try VoicemailTranscriptDecoder.decode(data: emptyText, id: nanID).text == "")
    }

    func verifyEmptyExtensionAndReadOnlyExport(
        exporter: VoicemailAssetExporter, store: VoicemailFixtureBuilder, goodID: String, emptyExtID: String
    ) throws {
        let outDir = store.homeURL.appendingPathComponent("ExportOut", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        do {
            _ = try exporter.export(id: emptyExtID, to: outDir.appendingPathComponent("empty.amr"))
            Issue.record("Expected unsafe_voicemail_asset on empty ZFILETYPE")
        } catch let err as SmithError {
            #expect(err.code == "unsafe_voicemail_asset" && err.exitCode == .runtimeOrUncertainFailure)
        }

        let lockedDir = store.homeURL.appendingPathComponent("ReadOnlyOut", isDirectory: true)
        try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path) }
        do {
            _ = try exporter.export(id: goodID, to: lockedDir.appendingPathComponent("nested/clip.amr"))
            Issue.record("Expected export_failed on unwritable parent directory")
        } catch let err as SmithError {
            #expect(err.code == "export_failed" && err.exitCode == .runtimeOrUncertainFailure)
        }
    }

    func verifyCancelledStageCleansUpAndInvalidIDPrecedesML(
        binary: URL, store: VoicemailFixtureBuilder, goodID: String
    ) async throws {
        let stageRoot = store.homeURL.appendingPathComponent("CancelStage", isDirectory: true)
        try FileManager.default.createDirectory(at: stageRoot, withIntermediateDirectories: true)
        let stager = VoicemailStagingService(dataStoreURL: store.dataStoreURL, environment: makePhoneTestEnvironment())
        let cancelledTask = Task {
            while !Task.isCancelled { await Task.yield() }
            return try stager.stage(id: goodID, temporaryRoot: stageRoot)
        }
        cancelledTask.cancel()
        do {
            _ = try await cancelledTask.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            let leftovers = try FileManager.default.contentsOfDirectory(at: stageRoot, includingPropertiesForKeys: nil)
            #expect(leftovers.isEmpty)
        }

        let noMLBinDir = store.homeURL.appendingPathComponent("NoMLBin", isDirectory: true)
        try FileManager.default.createDirectory(at: noMLBinDir, withIntermediateDirectories: true)
        let isolatedCobble = noMLBinDir.appendingPathComponent("cobble")
        try FileManager.default.copyItem(at: binary, to: isolatedCobble)
        let badIDRun = try await TestCLI.run(isolatedCobble, ["transcribe", "--voicemail", "not-a-uuid"],
                                             home: store.homeURL.path)
        #expect(badIDRun.exitCode == 2)
        #expect(badIDRun.stdout.contains("\"code\":\"invalid_voicemail_id\""))
    }

    static func binaryArchive(_ objectsBody: String) throws -> Data {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>$archiver</key><string>NSKeyedArchiver</string>
            <key>$objects</key><array>\(objectsBody)</array>
            <key>$top</key><dict><key>root</key><dict><key>CF$UID</key><integer>1</integer></dict></dict>
            <key>$version</key><integer>100000</integer>
        </dict>
        </plist>
        """
        let plist = try PropertyListSerialization.propertyList(from: Data(xml.utf8), format: nil)
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }
}
