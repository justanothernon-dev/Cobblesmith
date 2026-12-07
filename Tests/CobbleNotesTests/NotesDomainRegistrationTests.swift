import CobbleNotes
import Foundation
import SmithCore
import Testing

@Suite("CobbleNotes Slice 1 Domain Registration and Passive Doctor Acceptance")
struct NotesDomainRegistrationTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("CobbleNotesDomain registers notes with allowDirect false, notes writeLane, and optional account scoping")
    func registersNotesDomainDescriptorContract() {
        let registry = DomainRegistry()
        CobbleNotesDomain.register(in: registry)
        let desc = registry.descriptor(for: "notes")
        #expect(desc != nil)
        #expect(desc?.id == "notes")
        #expect(desc?.writeLane == "notes")
        #expect(desc?.capabilityLevels == ["r", "rw"])
        #expect(desc?.allowDirect == false)
        #expect(desc?.requiresScopedAccounts == false)
    }

    @Test("Doctor maps all 6 TCCGrantState values for com.apple.Notes passively without launching Notes.app")
    func doctorProbesAllSixNotesAutomationGrantStatesPassively() throws {
        let allStates: [TCCGrantState] = [.granted, .denied, .notDetermined, .onDemand, .restricted, .unknown]
        for state in allStates {
            let env = StubNotesEnvironment(notesAutomation: state, fullDiskAccess: .granted)
            let registry = DomainRegistry(descriptors: [CobbleNotesDomain.descriptor])
            let report = try DoctorService(environment: env, registry: registry)
                .evaluate(executionMode: .permissionHost)
            #expect(report.permissions["notesAutomation"] == state.rawValue)
            if state == .denied {
                #expect(report.healthy == false)
                #expect(report.remediations.contains {
                    $0.contains("System Settings > Privacy & Security > Automation > Cobblesmith > Notes")
                })
            }
        }
    }

    @Test("Passive notes doctor diagnostics read 20-byte WAL header and sidecar sizes without opening SQLite")
    func passiveDoctorDiagnosticsInspectWalHeaderAndSidecars() throws {
        let storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-notes-doc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: storeDir) }

        var header = Data("SQLite format 3\0".utf8)
        header.append(contentsOf: [0x10, 0x00, 0x02, 0x02])
        #expect(header.count == 20)
        try header.write(to: storeDir.appendingPathComponent("NoteStore.sqlite"))
        try Data(repeating: 0xAA, count: 128).write(to: storeDir.appendingPathComponent("NoteStore.sqlite-shm"))
        try Data(repeating: 0xBB, count: 4_096).write(to: storeDir.appendingPathComponent("NoteStore.sqlite-wal"))

        let env = StubNotesEnvironment(notesAutomation: .onDemand, fullDiskAccess: .granted)
        let descriptor = CobbleNotesDomain.makeDescriptor(storeRootURL: storeDir)
        let registry = DomainRegistry(descriptors: [descriptor])
        let report = try DoctorService(environment: env, registry: registry)
            .evaluate(executionMode: .permissionHost, view: .full)

        let diag = try #require(report.diagnostic(NotesDoctorDiagnostic.self, forKey: "notes"))
        #expect(diag.fullDiskAccess == "granted")
        #expect(diag.storePresent == true)
        #expect(diag.walMode == true)
        #expect(diag.shmPresent == true)
        #expect(diag.walBytes == 4_096)
        #expect(diag.shortcutsBridgeInstalled == false)
        #expect(diag.availableActions.isEmpty)
    }

    @Test("NotesConfiguration validates unique case-insensitive aliases and non-empty accountId values")
    func validatesNotesConfigurationAliasesAndAccountIds() throws {
        let configURL = URL(fileURLWithPath: "/tmp/cobble-notes-config.json")
        let valid = Data("""
        {"accounts":[{"alias":"work","accountId":"11111111-2222-3333-4444-555555555555"}],"defaultAccount":"work"}
        """.utf8)
        try NotesConfiguration.validate(valid, url: configURL)

        let duplicateAliases = Data("""
        {"accounts":[
          {"alias":"Work","accountId":"11111111-2222-3333-4444-555555555555"},
          {"alias":"work","accountId":"66666666-7777-8888-9999-000000000000"}
        ]}
        """.utf8)
        assertInvalidConfig { try NotesConfiguration.validate(duplicateAliases, url: configURL) }

        let blankAccountId = Data(#"{"accounts":[{"alias":"work","accountId":"   "}]}"#.utf8)
        assertInvalidConfig { try NotesConfiguration.validate(blankAccountId, url: configURL) }
    }

    @Test("Slice 1 lands GLOSSARY Notes terms, ADR 0014, and RemindersSmokeReaper shared prefix reuse")
    func glossaryAdr0014AndSmokePrefixReuseExist() throws {
        let glossary = try String(contentsOf: repoRoot.appendingPathComponent("GLOSSARY.md"), encoding: .utf8)
        let requiredTerms = [
            "## Notes", "**Notes Account**:", "**Notes Folder**:", "**Smart Folder**:", "**Note**:",
            "**Locked Note**:", "**Note Section**:", "**Note Tag**:", "**Note Link**:",
            "**Checklist Item**:", "**Note Attachment**:", "**Embedded Transcript**:"
        ]
        for term in requiredTerms {
            #expect(glossary.contains(term), "Missing \(term) in GLOSSARY.md")
        }

        let adr0014 = repoRoot.appendingPathComponent(
            "docs/adr/0014-split-notes-between-sqlite-reads-and-public-notes-writes.md"
        )
        #expect(FileManager.default.fileExists(atPath: adr0014.path))

        let reaperSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/CobbleReminders/Writes/RemindersSmokeReaper.swift"),
            encoding: .utf8
        )
        #expect(reaperSource.contains("SmithSmokePrefix.requiredPrefix"))
    }

    private func assertInvalidConfig(_ block: () throws -> Void) {
        do {
            try block()
            Issue.record("Expected invalid_config SmithError")
        } catch let error as SmithError {
            #expect(error.code == "invalid_config")
            #expect(error.exitCode == .usageError)
        } catch {
            Issue.record("Expected SmithError(invalid_config), got \(error)")
        }
    }
}

private struct StubNotesEnvironment: SystemEnvironment {
    let notesAutomation: TCCGrantState
    let fullDiskAccess: TCCGrantState
    var isInteractiveTTY: Bool { false }
    var isLiveEnvironment: Bool { false }

    func inspectSnapshot(executionMode: DoctorExecutionMode) -> SystemSnapshot {
        SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: executionMode,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: [],
            permissions: PermissionSummary(fullDiskAccess: fullDiskAccess),
            phoneNumberMetadataReady: true,
            bundledSkills: []
        )
    }

    func automationAccess(bundleIdentifier: String) -> TCCGrantState {
        bundleIdentifier == "com.apple.Notes" ? notesAutomation : .onDemand
    }

    func requestContactsAccess() throws -> ContactsAccessStatus { .granted }
    func requestAccessibilityAccess() -> TCCGrantState { .granted }
}
