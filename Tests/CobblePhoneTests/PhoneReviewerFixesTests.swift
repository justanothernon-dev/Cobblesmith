import CobblePhone
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

@Suite("CobblePhone Reviewer Fixes Coverage")
struct PhoneReviewerFixesTests {
    @Test("CallsDoctorDiagnostic and VoicemailDoctorDiagnostic report schemaSupported true on empty stores")
    func doctorDiagnosticsHandleEmptyUnsupportedAndNonLiveStores() throws {
        let emptyCalls = try CallsFixtureBuilder(prefix: "cbl-doc-c-empty")
        defer { emptyCalls.cleanup() }
        let emptyCallsDiag = CallsDoctorDiagnostic.inspect(
            fullDiskAccess: .granted,
            storeURL: emptyCalls.databaseURL
        )
        #expect(emptyCallsDiag.storePresent == true)
        #expect(emptyCallsDiag.shmPresent == true)
        #expect(emptyCallsDiag.schemaSupported == true)
        #expect(emptyCallsDiag.newestCallAt == nil)

        let nonLiveCallsDiag = CallsDoctorDiagnostic.inspect(
            fullDiskAccess: .granted,
            storeURL: emptyCalls.databaseURL,
            probeStore: false
        )
        #expect(nonLiveCallsDiag.storePresent == false)
        #expect(nonLiveCallsDiag.schemaSupported == nil)

        let brokenCalls = try CallsFixtureBuilder(
            prefix: "cbl-doc-c-broken",
            includeServiceProviderColumn: false
        )
        defer { brokenCalls.cleanup() }
        let brokenCallsDiag = CallsDoctorDiagnostic.inspect(
            fullDiskAccess: .granted,
            storeURL: brokenCalls.databaseURL
        )
        #expect(brokenCallsDiag.schemaSupported == false)

        let emptyVM = try VoicemailFixtureBuilder(prefix: "cbl-doc-v-empty")
        defer { emptyVM.cleanup() }
        let emptyVMDiag = VoicemailDoctorDiagnostic.inspect(
            fullDiskAccess: .granted,
            dataStoreURL: emptyVM.dataStoreURL
        )
        #expect(emptyVMDiag.storePresent == true)
        #expect(emptyVMDiag.shmPresent == true)
        #expect(emptyVMDiag.schemaSupported == true)
        #expect(emptyVMDiag.newestVoicemailAt == nil)

        let nonLiveVMDiag = VoicemailDoctorDiagnostic.inspect(
            fullDiskAccess: .granted,
            dataStoreURL: emptyVM.dataStoreURL,
            probeStore: false
        )
        #expect(nonLiveVMDiag.storePresent == false)
        #expect(nonLiveVMDiag.schemaSupported == nil)
    }

    @Test("SmithPropertyArchive treats CF$UID 0 ($null) as nil and tolerates non-String NSDictionary keys")
    func propertyArchiveHandlesNullUIDAndNonStringDictionaryKeys() throws {
        let archiveData = try Self.makeBinaryKeyedArchive(objectsBody: Self.nullFieldArchiveXML)
        let archive = try SmithPropertyArchive(data: archiveData)
        #expect(archive.string(for: "ckSymbolicColorName") == nil)
        #expect(archive.string(for: "transcriptionString") == nil)

        let root = try #require(archive.rootObject as? [String: Any])
        let metadata = try #require(root["metadata"] as? [String: Any])
        #expect(metadata["validKey"] as? String == "kept")
        #expect(metadata["nullValuedKey"] == nil)

        let decoded = try VoicemailTranscriptDecoder.decode(
            data: archiveData,
            id: "11111111-2222-4333-8444-555555555555"
        )
        #expect(decoded.text == "Callback requested")
        #expect(decoded.segments.count == 1)

        let allNullData = try Self.makeBinaryKeyedArchive(objectsBody: Self.allNullTranscriptXML)
        do {
            _ = try VoicemailTranscriptDecoder.decode(
                data: allNullData,
                id: "11111111-2222-4333-8444-555555555555"
            )
            Issue.record("Expected transcript_decode_failed when transcriptionString and segments are both $null")
        } catch let error as SmithError {
            #expect(error.code == "transcript_decode_failed")
        }
    }

    @Test("Bare cobble phone, phone calls, and phone voicemail print subcommand help with exit 0")
    func bareCallsAndVoicemailCommandsPrintHelp() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let phoneHelp = try await TestCLI.run(binary, ["phone"])
        #expect(phoneHelp.exitCode == 0)
        #expect(phoneHelp.stdout.contains("SUBCOMMANDS"))
        #expect(phoneHelp.stdout.contains("calls"))
        #expect(phoneHelp.stdout.contains("voicemail"))

        let callsHelp = try await TestCLI.run(binary, ["phone", "calls"])
        #expect(callsHelp.exitCode == 0)
        #expect(callsHelp.stdout.contains("SUBCOMMANDS"))
        #expect(callsHelp.stdout.contains("list"))
        #expect(callsHelp.stdout.contains("get"))

        let vmHelp = try await TestCLI.run(binary, ["phone", "voicemail"])
        #expect(vmHelp.exitCode == 0)
        #expect(vmHelp.stdout.contains("SUBCOMMANDS"))
        #expect(vmHelp.stdout.contains("list"))
        #expect(vmHelp.stdout.contains("get"))
        #expect(vmHelp.stdout.contains("export"))
        #expect(!vmHelp.stdout.contains("\n  search "))
        #expect(!vmHelp.stdout.contains("\n  transcript "))
        #expect(!vmHelp.stdout.contains("\n  stage "))
    }

    @Test("Empty --contact/--from throw usage_error, NBSP addresses match, and staging failure exits 5")
    func emptyFiltersNBSPAddressesAndStagingFailureExitCode() throws {
        let callsFixture = try CallsFixtureBuilder(prefix: "cbl-nbsp")
        defer { callsFixture.cleanup() }
        try callsFixture.insertCall(SyntheticCallSpec(
            uniqueID: "99999999-8888-4777-8666-555555555555",
            date: Date(timeIntervalSince1970: 1_796_572_800),
            address: "+1\u{00A0}(415)\u{202F}555-0101"
        ))
        let callsService = CallsService(
            storeURL: callsFixture.databaseURL,
            environment: makePhoneTestEnvironment()
        )
        let matched = try callsService.list(CallsListFilter(contact: "+14155550101"))
        #expect(matched.results.count == 1)

        do {
            _ = try callsService.list(CallsListFilter(contact: "   "))
            Issue.record("Expected usage_error on whitespace --contact")
        } catch let error as SmithError {
            #expect(error.code == "usage_error" && error.exitCode == .usageError)
        }

        let vmFixture = try VoicemailFixtureBuilder(prefix: "cbl-vstage")
        defer { vmFixture.cleanup() }
        let vmID = "88888888-7777-4666-8555-444444444444"
        try vmFixture.insertVoicemail(SyntheticVoicemailSpec(
            uuidString: vmID,
            dateCreated: Date(timeIntervalSince1970: 1_796_572_800),
            audioBytes: Data("#!AMR\n".utf8)
        ))
        let vmService = VoicemailService(
            dataStoreURL: vmFixture.dataStoreURL,
            environment: makePhoneTestEnvironment()
        )
        do {
            _ = try vmService.list(VoicemailListFilter(from: ""))
            Issue.record("Expected usage_error on empty --from")
        } catch let error as SmithError {
            #expect(error.code == "usage_error" && error.exitCode == .usageError)
        }

        let stager = VoicemailStagingService(
            dataStoreURL: vmFixture.dataStoreURL,
            environment: makePhoneTestEnvironment()
        )
        let missingRoot = vmFixture.homeURL.appendingPathComponent("no-such-parent/missing", isDirectory: true)
        do {
            _ = try stager.stage(id: vmID, temporaryRoot: missingRoot)
            Issue.record("Expected voicemail_stage_failed when temporaryRoot does not exist")
        } catch let error as SmithError {
            #expect(error.code == "voicemail_stage_failed")
            #expect(error.exitCode == .runtimeOrUncertainFailure)
        }
    }

    @Test("FDA status preserves unknown/restricted, tab-padded and pk-like Call IDs match, and unreadable AMR is false")
    func fdaStatusPreservationTabAndPkCallIDsAndUnreadableAudio() throws {
        let calls = try CallsFixtureBuilder(prefix: "cbl-tab")
        defer { calls.cleanup() }
        let baseDate = Date(timeIntervalSince1970: 1_796_572_800)
        try calls.insertCall(.init(uniqueID: "\tTABCASE\t", date: baseDate, duration: 7))
        let nullPK = try calls.insertCall(.init(uniqueID: nil, date: baseDate.addingTimeInterval(5), duration: 11))
        try calls.insertCall(.init(uniqueID: "pk-\(nullPK)", date: baseDate.addingTimeInterval(10), duration: 22))

        for state in [TCCGrantState.unknown, .restricted] {
            let gated = CallsService(storeURL: calls.databaseURL,
                                     environment: makePhoneTestEnvironment(fullDiskAccess: state))
            do {
                _ = try gated.list()
                Issue.record("Expected full_disk_access_required")
            } catch let err as SmithError {
                #expect(err.code == "full_disk_access_required" && err.payload.status == state.rawValue)
            }
        }

        let service = CallsService(storeURL: calls.databaseURL, environment: makePhoneTestEnvironment())
        #expect(try service.get(id: "TABCASE").results.first?.durationSeconds == 7)
        #expect(try service.get(id: "pk-\(nullPK)").results.first?.durationSeconds == 22)

        let store = try VoicemailFixtureBuilder(prefix: "cbl-mode000")
        defer { store.cleanup() }
        let lockedID = "66666666-6666-4666-8666-666666666601"
        try store.insertVoicemail(.init(uuidString: lockedID, dateCreated: baseDate, fileType: "amr",
                                        audioBytes: Data("#!AMR\n".utf8)))
        let audioFile = store.assetsURL.appendingPathComponent("66/\(lockedID).amr")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: audioFile.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: audioFile.path) }

        let vmService = VoicemailService(dataStoreURL: store.dataStoreURL, environment: makePhoneTestEnvironment())
        #expect(try vmService.get(id: lockedID).results.first?.hasAudio == false)
        let gatedVM = VoicemailService(dataStoreURL: store.dataStoreURL,
                                       environment: makePhoneTestEnvironment(fullDiskAccess: .unknown))
        do {
            _ = try gatedVM.list()
            Issue.record("Expected full_disk_access_required")
        } catch let err as SmithError {
            #expect(err.code == "full_disk_access_required" && err.payload.status == "unknown")
        }
    }

    @Test("Streaming voicemail stage lease cleans up on peer EOF and refuses in-host Apple Speech")
    func streamingStageLeaseCleansOnPeerEOFAndRefusesInHostApple() async throws {
        let store = try VoicemailFixtureBuilder(prefix: "cbl-lease")
        defer { store.cleanup() }
        let id = "77777777-7777-4777-8777-777777777701"
        try store.insertVoicemail(.init(
            uuidString: id, dateCreated: Date(timeIntervalSince1970: 1_796_572_800),
            fileType: "amr", audioBytes: Data("#!AMR\n".utf8)
        ))
        let host = try await store.startHost()
        defer { host.stop() }

        let client = PermissionHostClient(
            paths: PermissionHostPaths.default(environment: ["HOME": store.homeURL.path]),
            buildCommit: "voicemail-acceptance-v1"
        )
        let req = PermissionHostWireRequest(
            kind: .streaming, lane: .concurrent, buildCommit: "voicemail-acceptance-v1",
            callerCwd: store.homeURL.path, callerInteractiveTTY: false,
            arguments: ["phone", "voicemail", "stage", "--", id]
        )
        var capturedDir: String?
        do {
            _ = try await client.withStreamingLease(req) { line in
                let root = try decodePhoneJSON(line)
                let first = try #require((root["results"] as? [[String: Any]])?.first)
                let dir = try #require(first["tempDir"] as? String)
                #expect(FileManager.default.fileExists(atPath: dir))
                capturedDir = dir
                throw CancellationError()
            }
        } catch is CancellationError {
            // Expected: simulate abrupt caller exit without caller-side cleanup.
        }
        let stagedDir = try #require(capturedDir)
        var cleaned = false
        for _ in 0..<40 {
            if !FileManager.default.fileExists(atPath: stagedDir) { cleaned = true; break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(cleaned, Comment(rawValue: "Host did not remove staged dir on peer EOF: \(stagedDir)"))

        let binary = try await TestCLI.buildIfMissing()
        let inHostApple = try await TestCLI.run(
            binary, ["transcribe", "--voicemail", id, "--engine", "apple"],
            home: store.homeURL.path, environment: ["COBBLE_IN_PERMISSION_HOST": "1"]
        )
        #expect(inHostApple.exitCode == 4 && inHostApple.stdout.contains("\"code\":\"direct_not_allowed\""))
    }
}

private extension PhoneReviewerFixesTests {
    static let nullFieldArchiveXML = """
        <string>$null</string>
        <dict>
            <key>$class</key><dict><key>CF$UID</key><integer>2</integer></dict>
            <key>ckSymbolicColorName</key><dict><key>CF$UID</key><integer>0</integer></dict>
            <key>transcriptionString</key><dict><key>CF$UID</key><integer>0</integer></dict>
            <key>segments</key><dict><key>CF$UID</key><integer>3</integer></dict>
            <key>metadata</key><dict><key>CF$UID</key><integer>5</integer></dict>
        </dict>
        <dict><key>$classname</key><string>VMVoicemailTranscript</string></dict>
        <dict>
            <key>$class</key><dict><key>CF$UID</key><integer>6</integer></dict>
            <key>NS.objects</key>
            <array><dict><key>CF$UID</key><integer>4</integer></dict></array>
        </dict>
        <dict>
            <key>$class</key><dict><key>CF$UID</key><integer>7</integer></dict>
            <key>substring</key><string>Callback requested</string>
            <key>confidence</key><real>0.91</real>
        </dict>
        <dict>
            <key>$class</key><dict><key>CF$UID</key><integer>8</integer></dict>
            <key>NS.keys</key>
            <array><integer>42</integer><string>validKey</string><string>nullValuedKey</string></array>
            <key>NS.objects</key>
            <array>
                <string>numeric-key-entry</string><string>kept</string>
                <dict><key>CF$UID</key><integer>0</integer></dict>
            </array>
        </dict>
        <dict><key>$classname</key><string>NSArray</string></dict>
        <dict><key>$classname</key><string>VMVoicemailTranscriptSegment</string></dict>
        <dict><key>$classname</key><string>NSDictionary</string></dict>
        """

    static let allNullTranscriptXML = """
        <string>$null</string>
        <dict>
            <key>$class</key><dict><key>CF$UID</key><integer>2</integer></dict>
            <key>transcriptionString</key><dict><key>CF$UID</key><integer>0</integer></dict>
            <key>segments</key><dict><key>CF$UID</key><integer>0</integer></dict>
        </dict>
        <dict><key>$classname</key><string>VMVoicemailTranscript</string></dict>
        """

    static func makeBinaryKeyedArchive(objectsBody: String) throws -> Data {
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
