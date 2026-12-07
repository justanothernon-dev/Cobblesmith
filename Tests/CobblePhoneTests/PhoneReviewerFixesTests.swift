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

    @Test("Bare cobble calls and cobble voicemail print subcommand help with exit 0")
    func bareCallsAndVoicemailCommandsPrintHelp() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let callsHelp = try await TestCLI.run(binary, ["calls"])
        #expect(callsHelp.exitCode == 0)
        #expect(callsHelp.stdout.contains("SUBCOMMANDS"))
        #expect(callsHelp.stdout.contains("list"))
        #expect(callsHelp.stdout.contains("get"))

        let vmHelp = try await TestCLI.run(binary, ["voicemail"])
        #expect(vmHelp.exitCode == 0)
        #expect(vmHelp.stdout.contains("SUBCOMMANDS"))
        #expect(vmHelp.stdout.contains("export"))
        #expect(!vmHelp.stdout.contains("stage"))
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

    private static let nullFieldArchiveXML = """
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

    private static let allNullTranscriptXML = """
        <string>$null</string>
        <dict>
            <key>$class</key><dict><key>CF$UID</key><integer>2</integer></dict>
            <key>transcriptionString</key><dict><key>CF$UID</key><integer>0</integer></dict>
            <key>segments</key><dict><key>CF$UID</key><integer>0</integer></dict>
        </dict>
        <dict><key>$classname</key><string>VMVoicemailTranscript</string></dict>
        """

    private static func makeBinaryKeyedArchive(objectsBody: String) throws -> Data {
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
