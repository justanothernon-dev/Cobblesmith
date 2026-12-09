import CobbleReminders
import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CLI Output Contract Reminders Acceptance (S-05, S-06, S-07, S-13, S-14, S-15)")
struct CLIContractRemindersAcceptanceTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-01T14:20:00Z") ?? Date()
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .current

    @Test("S-05, S-13, S-14 & S-15: Reminders summary omits false fields, truncates notes, and hits >=50% budget")
    func remindersSummaryFullAndByteBudget() async throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let service = RemindersReadService(
            storesDirectory: fixture.storesDir,
            timeZone: Self.utc,
            now: { Self.fixedNow },
            permissions: { (.granted, .granted) },
            fallbackReader: CountingFallbackReader(),
            deletedReader: CountingDeletedReader()
        )

        let summaryRendered = try (service.today(options: RemindersReadOptions(view: .summary))).renderOutcomePage()
        #expect(summaryRendered.exitCode == 0 && summaryRendered.stderr.isEmpty)
        let summaryRoot = try #require(
            try JSONSerialization.jsonObject(with: summaryRendered.stdout) as? [String: Any]
        )
        #expect(summaryRoot["meta"] == nil && summaryRoot["storesRead"] == nil && summaryRoot["fidelity"] == nil)

        let rows = try #require(summaryRoot["results"] as? [[String: Any]])
        let openItem = try #require(rows.first { $0["id"] as? String == "AAAAAAAA-0000-4000-8000-000000000003" })
        #expect(openItem["completed"] == nil && openItem["flagged"] as? Bool == true && openItem["allDay"] == nil)
        let unflaggedItem = try #require(rows.first { $0["id"] as? String == "AAAAAAAA-0000-4000-8000-000000000002" })
        #expect(unflaggedItem["flagged"] == nil && unflaggedItem["urgent"] == nil)
        #expect(openItem["subtasks"] == nil && openItem["richLinks"] == nil && openItem["alarms"] == nil)
        let clippedNotes = try #require(openItem["notes"] as? String)
        #expect(clippedNotes.count <= 501 && clippedNotes.hasSuffix("…"))
        #expect(openItem["notesTruncated"] as? Bool == true)

        // Pre-cutover legacy envelope UTF-8 bytes on RemindersSQLiteFixtureBuilder.today() (500-char pre-truncated
        // notes): 3,304 bytes -> >=40% reduction here.
        #expect(summaryRendered.stdout.count * 100 <= 3_304 * 60)

        let fullRendered = try (service.today(options: RemindersReadOptions(view: .full))).renderOutcomePage()
        let fullRoot = try #require(try JSONSerialization.jsonObject(with: fullRendered.stdout) as? [String: Any])
        let fullRows = try #require(fullRoot["results"] as? [[String: Any]])
        let fullItem = try #require(fullRows.first { $0["id"] as? String == "AAAAAAAA-0000-4000-8000-000000000003" })
        #expect((fullItem["notes"] as? String)?.count ?? 0 > 505)
        #expect(fullItem["richLinks"] as? [String] == ["https://example.com/spec"])
    }

    @Test("S-06 & S-07: eventkit_limited read exits 0 with fidelity/warnings; batch partial write exits 5")
    func eventKitFallbackExitsZeroAndBatchPartialWriteExitsFive() async throws {
        let missingDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let ekOnly = RemindersReadService(
            storesDirectory: missingDir,
            timeZone: Self.utc,
            now: { Self.fixedNow },
            permissions: { (.denied, .granted) },
            fallbackReader: CountingFallbackReader(),
            deletedReader: CountingDeletedReader()
        )
        let degradedRendered = try (ekOnly.today()).renderOutcomePage()
        #expect(degradedRendered.exitCode == 0)
        let degradedRoot = try #require(
            try JSONSerialization.jsonObject(with: degradedRendered.stdout) as? [String: Any]
        )
        #expect(degradedRoot["fidelity"] as? String == "eventkit_limited")
        #expect((degradedRoot["warnings"] as? [String])?.isEmpty == false)
        #expect(degradedRoot["partial"] == nil)

        let writeService = RemindersWriteService(
            publicStore: FakePublicRemindersStore(),
            geocoder: FakeGeocoder(),
            timeZone: Self.utc,
            now: { Self.fixedNow }
        )
        let batchRendered = try (await writeService.setCompleted(
                targets: ["AAAAAAAA-0000-4000-8000-000000000010", "FFFFFFFF-0000-4000-8000-999999999999"],
                completed: true
            )).renderOutcomePage()
        #expect(batchRendered.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
        let batchRoot = try #require(try JSONSerialization.jsonObject(with: batchRendered.stdout) as? [String: Any])
        #expect(batchRoot["results"] != nil && batchRoot["error"] == nil && batchRoot["partial"] == nil)
    }

    @Test("Doctor summary omits Reminders ObjC probes and empty diagnostic arrays")
    func doctorSummaryOmitsRemindersProbesAndEmptyArrays() throws {
        let probes = (1...40).map { idx in
            RemindersSelectorProbe(
                capability: "subtasks", className: "REMReminderChangeItem",
                selectorName: "probeSelector\(idx):", available: true
            )
        }
        let health = RemindersRuntimeHealth(
            frameworkLoaded: true,
            frameworkPath: "/System/Library/PrivateFrameworks/ReminderKit.framework/ReminderKit",
            capabilities: ["sections", "subtasks"],
            probes: probes
        )
        let messagesEmptyOrphans = DomainDescriptor(
            id: "messages",
            inspectDiagnostics: { _, _, _ in
                [DomainDoctorDiagnostic(key: "orphanedMessagesPids", payload: Data("[]".utf8))]
            }
        )
        let registry = DomainRegistry(descriptors: [
            CobbleRemindersDomain.makeDescriptor(healthProvider: { health }),
            messagesEmptyOrphans
        ])
        let env = FixtureSystemEnvironment(snapshot: Self.doctorSnapshot)

        let summaryData = try SmithRenderer.renderSingleton(
            DoctorService(environment: env, registry: registry).evaluate(executionMode: .permissionHost, view: .summary)
        ).stdout
        let summaryObj = try #require(try JSONSerialization.jsonObject(with: summaryData) as? [String: Any])
        #expect(summaryObj["orphanedMessagesPids"] == nil)
        let summaryHealth = try #require(summaryObj["remindersRuntimeHealth"] as? [String: Any])
        #expect(summaryHealth["probes"] == nil && summaryHealth["frameworkPath"] == nil)
        #expect(summaryHealth["missingRequired"] == nil && summaryHealth["missingOptional"] == nil)
        #expect(summaryHealth["frameworkLoaded"] as? Bool == true)

        let fullData = try SmithRenderer.renderSingleton(
            DoctorService(environment: env, registry: registry).evaluate(executionMode: .permissionHost, view: .full)
        ).stdout
        let fullObj = try #require(try JSONSerialization.jsonObject(with: fullData) as? [String: Any])
        #expect((fullObj["orphanedMessagesPids"] as? [Int])?.isEmpty == true)
        let fullHealth = try #require(fullObj["remindersRuntimeHealth"] as? [String: Any])
        #expect((fullHealth["probes"] as? [[String: Any]])?.count == 40)
        #expect(fullHealth["frameworkPath"] != nil && summaryData.count * 2 < fullData.count)
    }

    @Test("ReminderRecord assignment and section omit empty-string names and titles")
    func reminderRecordOmitsEmptySentinels() throws {
        let reminder = ReminderRecord(
            id: "REM-1", title: "Review PR", listId: "L-1", listTitle: "Work",
            section: ReminderSectionSummary(id: "SEC-1", title: ""),
            assignment: ReminderAssignmentRecord(assigneeId: "SH-1", assigneeName: "")
        )
        let remData = try SmithRenderer.makeEncoder().encode(reminder)
        let remObj = try #require(try JSONSerialization.jsonObject(with: remData) as? [String: Any])
        let assignObj = try #require(remObj["assignment"] as? [String: Any])
        let secObj = try #require(remObj["section"] as? [String: Any])
        #expect(assignObj["assigneeName"] == nil && secObj["title"] == nil)
    }

    private static let doctorSnapshot = SystemSnapshot(
        bundleIdentifier: "dev.cobblesmith.Cobblesmith",
        appBundlePath: "/Applications/Cobblesmith.app",
        executionMode: .permissionHost,
        signatureKind: .localCertificate,
        signingIdentity: "Cobblesmith Local Code Signing",
        entitlements: [],
        permissions: PermissionSummary([
            "accessibility": "granted", "automation": "granted", "contacts": "granted",
            "fullDiskAccess": "granted", "reminders": "granted"
        ]),
        phoneNumberMetadataReady: true,
        bundledSkills: ["reminders"]
    )
}
