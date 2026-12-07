import Foundation
import SmithCore
import SmithTestSupport
import Testing

private struct SampleWindowExtras: SmithDomainOutcomeExtras, Codable {
    let windowLabel: String?
}

private struct SampleListRow: Codable, Sendable, Equatable {
    let id: String
    let title: String
    let flagged: Bool?
}

@Suite("CLI Output Contract Foundation Acceptance (S-01..S-05, S-12, S-14, S-15)")
struct CLIContractFoundationAcceptanceTests {
    @Test("S-01 & S-02: SmithRenderer formats one-item-per-line single JSON and collapses empty results")
    func rendererFormatsOneItemPerLineAndCollapsesEmpty() throws {
        let rows = [
            SampleListRow(id: "row-1", title: "First item", flagged: nil),
            SampleListRow(id: "row-2", title: "Second item", flagged: true)
        ]
        let page = SmithPage(
            outcome: SmithOutcome(nextCursor: "cur-2", warnings: ["Partial source"], total: 9, dryRun: true),
            extras: SampleWindowExtras(windowLabel: "2026-W49"),
            results: rows
        )
        let rendered = try SmithRenderer.renderList(page)
        #expect(rendered.exitCode == SmithExitCode.success.rawValue)
        #expect(rendered.stderr.isEmpty)

        let text = try #require(String(data: rendered.stdout, encoding: .utf8))
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.count == 5)
        let expectedHeader = #"{"dryRun":true,"nextCursor":"cur-2","total":9,"#
            + #""warnings":["Partial source"],"windowLabel":"2026-W49","results":["#
        #expect(String(lines[0]) == expectedHeader)
        #expect(String(lines[1]) == #"{"id":"row-1","title":"First item"},"#)
        #expect(String(lines[2]) == #"{"flagged":true,"id":"row-2","title":"Second item"}"#)
        #expect(String(lines[3]) == "]}")
        #expect(String(lines[4]).isEmpty)
        _ = try JSONSerialization.jsonObject(with: rendered.stdout)

        let emptyClean = try SmithRenderer.renderList(
            SmithPage(outcome: SmithOutcome(warnings: [], dryRun: false), results: [SampleListRow]())
        )
        #expect(String(data: emptyClean.stdout, encoding: .utf8) == "{\"results\":[]}\n")
        #expect(emptyClean.stderr.isEmpty && emptyClean.exitCode == 0)

        let emptyWarned = try SmithRenderer.renderList(
            SmithPage(outcome: SmithOutcome(warnings: ["Skipped store"]), results: [SampleListRow]())
        )
        #expect(
            String(data: emptyWarned.stdout, encoding: .utf8)
                == #"{"warnings":["Skipped store"],"results":[]}"# + "\n"
        )

        let partialBatch = SmithPage(results: rows, hasBatchPartialFailure: true)
        #expect(partialBatch.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(try SmithRenderer.renderList(partialBatch).exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
    }

    @Test("S-04 & S-05: Fatal errors carry version/commit + retrySafe:false; SmithTextTruncation preserves graphemes")
    func errorMetadataAndGraphemeSafeTruncation() throws {
        let fatal = SmithError(code: "not_found", message: "Missing record.", exitCode: .notFound, retrySafe: false)
        let rendered = SmithRenderer.renderError(fatal)
        #expect(rendered.exitCode == SmithExitCode.notFound.rawValue)
        #expect(rendered.stderr.isEmpty)
        let root = try #require(try JSONSerialization.jsonObject(with: rendered.stdout) as? [String: Any])
        let errObj = try #require(root["error"] as? [String: Any])
        #expect(errObj["code"] as? String == "not_found")
        #expect(errObj["retrySafe"] as? Bool == false)
        #expect(errObj["version"] as? String == SmithCore.version)
        #expect(errObj["commit"] as? String == SmithCore.buildCommit)

        let shortText = SmithTextTruncation.truncate("  Hello world  ", maxCharacters: 20)
        #expect(shortText.text == "Hello world" && shortText.truncated == false)

        let wordCut = SmithTextTruncation.truncate("Alpha beta gamma delta epsilon", maxCharacters: 20)
        #expect(wordCut.truncated == true && wordCut.text == "Alpha beta gamma…")

        let emojiInput = String(repeating: "👨‍👩‍👧‍👦", count: 12)
        let emojiCut = SmithTextTruncation.truncate(emojiInput, maxCharacters: 8)
        #expect(emojiCut.truncated == true)
        #expect(emojiCut.text == String(repeating: "👨‍👩‍👧‍👦", count: 8) + "…")
    }

    @Test("S-03 & S-12: Singletons render flat and preserve all 9 distinct macOS TCC states")
    func singletonsPreserveAllNineTCCStates() throws {
        let snapshot = Self.makeNineStateSnapshot()
        let env = FixtureSystemEnvironment(snapshot: snapshot, isInteractiveTTY: true, contactsAfterPrompt: .granted)
        let emptyRegistry = DomainRegistry()

        let summaryDoctor = try DoctorService(environment: env, registry: emptyRegistry)
            .evaluate(executionMode: .permissionHost, view: .summary)
        let summaryData = try SmithRenderer.renderSingleton(summaryDoctor).stdout
        let summaryJSON = try #require(try JSONSerialization.jsonObject(with: summaryData) as? [String: Any])
        #expect(summaryJSON["meta"] == nil && summaryJSON["results"] == nil)
        #expect(summaryJSON["version"] as? String == SmithCore.version)
        #expect(summaryJSON["commit"] as? String == SmithCore.buildCommit)
        #expect(summaryJSON["healthy"] as? Bool == false)
        #expect(summaryJSON["phoneNumberMetadataReady"] as? Bool == false)
        #expect(summaryJSON["entitlements"] == nil && summaryJSON["bundledSkills"] == nil)
        #expect(summaryJSON["bundleIdentifier"] == nil && summaryJSON["appBundlePath"] == nil)
        #expect(summaryJSON["signingIdentity"] == nil)

        let perms = try #require(summaryJSON["permissions"] as? [String: String])
        let expectedStates: Set<String> = [
            "granted", "not_determined", "denied", "restricted",
            "write_only", "limited", "add_only", "on_demand", "unknown"
        ]
        #expect(Set(perms.values) == expectedStates)

        let fullDoctor = try DoctorService(environment: env, registry: emptyRegistry)
            .evaluate(executionMode: .permissionHost, view: .full)
        let fullJSON = try #require(
            try JSONSerialization.jsonObject(with: SmithRenderer.renderSingleton(fullDoctor).stdout) as? [String: Any]
        )
        #expect((fullJSON["entitlements"] as? [String])?.count == snapshot.entitlements.count)
        #expect((fullJSON["bundledSkills"] as? [String])?.count == snapshot.bundledSkills.count)
        #expect(fullJSON["bundleIdentifier"] as? String == "dev.cobblesmith.Cobblesmith")

        let authReport = try AuthorizeService(environment: env, registry: emptyRegistry)
            .authorize(executionMode: .permissionHost)
        let authJSON = try #require(
            try JSONSerialization.jsonObject(with: SmithRenderer.renderSingleton(authReport).stdout) as? [String: Any]
        )
        #expect(authJSON["meta"] == nil && authJSON["results"] == nil)
        #expect(authJSON["before"] == nil && authJSON["after"] == nil && authJSON["contactsPrompted"] == nil)
        #expect(authJSON["ok"] as? Bool == false)
        #expect(authJSON["newlyGranted"] as? [String] == ["contacts"])
        #expect((authJSON["prompted"] as? [String])?.contains("contacts") == true)

        let stopResult = PermissionHostStopResult(stopped: false, wasRunning: false, hint: "Host not running.")
        let stopJSON = try #require(
            try JSONSerialization.jsonObject(with: SmithRenderer.renderSingleton(stopResult).stdout) as? [String: Any]
        )
        #expect(stopJSON["stopped"] as? Bool == false && stopJSON["wasRunning"] as? Bool == false)
    }

    @Test("S-15: Default doctor (>=50%) and authorize (>=40%) meet UTF-8 byte-reduction budgets")
    func doctorAndAuthorizeMeetByteBudgets() throws {
        let healthyHost = SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: Self.sampleEntitlements,
            permissions: PermissionSummary(
                contacts: .notDetermined, calendars: .granted, photos: .granted,
                fullDiskAccess: .granted, accessibility: .granted, automation: .granted,
                extra: ["reminders": "granted"]
            ),
            phoneNumberMetadataReady: true,
            bundledSkills: Self.sampleSkills
        )
        let env = FixtureSystemEnvironment(
            snapshot: healthyHost, isInteractiveTTY: true, contactsAfterPrompt: .granted
        )
        let emptyRegistry = DomainRegistry()
        let doctorSummary = try DoctorService(environment: env, registry: emptyRegistry)
            .evaluate(executionMode: .permissionHost, view: .summary)
        // The `ml` object arrived after the baseline was taken, so the reduction is measured without it.
        let mlBytes = try SmithRenderer.makeEncoder().encode(["ml": doctorSummary.mlRuntime]).count - 1
        let doctorBytes = try SmithRenderer.renderSingleton(doctorSummary).stdout.count - mlBytes
        // Pre-cutover legacy envelope UTF-8 bytes on healthyHost: 1,092 bytes.
        #expect(doctorBytes * 100 <= 1_092 * 50, "Expected >=50% reduction, got \(doctorBytes) vs 1092")

        let authReport = try AuthorizeService(environment: env, registry: emptyRegistry)
            .authorize(executionMode: .permissionHost)
        let authBytes = try SmithRenderer.renderSingleton(authReport).stdout.count
        // Pre-cutover legacy envelope UTF-8 bytes on healthyHost authorize: 642 bytes.
        #expect(authBytes * 100 <= 642 * 60, "Expected >=40% reduction, got \(authBytes) vs 642")
    }

    @Test("S-03, S-04, S-05 & S-14: CLI singletons, scope commands, --full removal, and schema validation")
    func cliSingletonsScopeCommandsAndSchemas() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-pr1-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let removedFull = try await TestCLI.runIsolated(binary, ["doctor", "--direct", "--full"], home: home.path)
        #expect(removedFull.exitCode == SmithExitCode.usageError.rawValue)

        let doctorSummary = try await TestCLI.runIsolated(binary, ["doctor", "--direct"], home: home.path)
        #expect(doctorSummary.exitCode == 0 && doctorSummary.stderr.isEmpty)
        #expect(try await JSONSchemaChecker.violations(
            response: doctorSummary.stdout, command: ["doctor"], view: .summary
        ).isEmpty)

        let doctorFull = try await TestCLI.runIsolated(
            binary, ["doctor", "--direct", "--view", "full"], home: home.path
        )
        #expect(doctorFull.exitCode == 0 && doctorFull.stderr.isEmpty)
        #expect(try await JSONSchemaChecker.violations(
            response: doctorFull.stdout, command: ["doctor"], view: .full
        ).isEmpty)

        let stopOut = try await TestCLI.runIsolated(binary, ["stop-host"], home: home.path)
        #expect(stopOut.exitCode == 0 && stopOut.stderr.isEmpty)
        #expect(try await JSONSchemaChecker.violations(response: stopOut.stdout, command: ["stop-host"]).isEmpty)

        try await Self.assertScopeAndSingletonSchemas(binary: binary, home: home.path)
    }

    private static func assertScopeAndSingletonSchemas(binary: URL, home: String) async throws {
        for singleton in [["doctor"], ["authorize"], ["stop-host"]] {
            let schemaRun = try await TestCLI.runIsolated(binary, ["schema"] + singleton, home: home)
            #expect(schemaRun.exitCode == 0)
            let schemaObj = try #require(
                try JSONSerialization.jsonObject(with: Data(schemaRun.stdout.utf8)) as? [String: Any]
            )
            let props = schemaObj["properties"] as? [String: Any] ?? [:]
            #expect(props["error"] == nil, "Singleton \(singleton) schema must not declare top-level error")
            #expect(props["meta"] == nil && props["results"] == nil)
        }

        let created = try await TestCLI.runIsolated(
            binary, ["scope", "create", "agent-alpha", "--allow", "contacts:r"], home: home
        )
        #expect(created.exitCode == 0 && !created.stdout.contains("\"meta\"") && !created.stdout.contains("\"commit\""))
        #expect(try await JSONSchemaChecker.violations(response: created.stdout, command: ["scope", "create"]).isEmpty)

        let listed = try await TestCLI.runIsolated(binary, ["scope", "list"], home: home)
        #expect(listed.exitCode == 0 && listed.stdout.hasPrefix("{\"results\":[\n"))
        #expect(try await JSONSchemaChecker.violations(response: listed.stdout, command: ["scope", "list"]).isEmpty)

        let revoked = try await TestCLI.runIsolated(binary, ["scope", "revoke", "agent-alpha"], home: home)
        #expect(revoked.exitCode == 0)
        #expect(try await JSONSchemaChecker.violations(response: revoked.stdout, command: ["scope", "revoke"]).isEmpty)
    }

    private static let sampleEntitlements = [
        "com.apple.security.automation.apple-events",
        "com.apple.security.personal-information.addressbook",
        "com.apple.security.personal-information.calendars",
        "com.apple.security.personal-information.photos-library",
        "com.apple.security.temporary-exception.apple-events",
        "com.apple.security.cs.allow-unsigned-executable-memory"
    ]

    private static let sampleSkills = [
        "calendar", "cobblesmith-setup", "contacts", "mail",
        "photos", "reminders", "texting", "transcribe"
    ]

    private static func makeNineStateSnapshot() -> SystemSnapshot {
        SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: sampleEntitlements,
            permissions: PermissionSummary(
                contacts: .notDetermined,
                calendars: .writeOnly,
                photos: .limited,
                fullDiskAccess: .unknown,
                accessibility: .denied,
                automation: .onDemand,
                extra: [
                    "reminders": "granted",
                    "photosAdd": "add_only",
                    "managed": "restricted"
                ]
            ),
            phoneNumberMetadataReady: false,
            bundledSkills: sampleSkills
        )
    }
}
