import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("DoctorAuthorize Acceptance")
struct DoctorAuthorizeAcceptanceTests {
    @Test("Doctor is strictly read-only, never prompts, and reports healthy vs degraded remediation")
    func doctorReportsReadOnlyDiagnosticsWithoutPrompting() throws {
        let healthySnapshot = SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: ["com.apple.security.personal-information.addressbook"],
            permissions: PermissionSummary(
                contacts: .granted,
                fullDiskAccess: .granted,
                accessibility: .granted,
                automation: .onDemand
            ),
            phoneNumberMetadataReady: true,
            bundledSkills: ["photos"]
        )
        let healthyEnv = FixtureSystemEnvironment(snapshot: healthySnapshot, isInteractiveTTY: false)
        let healthyReport = try DoctorService(environment: healthyEnv).evaluate(executionMode: .permissionHost)

        #expect(healthyEnv.requestContactsCallCount == 0 && healthyEnv.requestAccessibilityCallCount == 0)
        #expect(healthyReport.healthy == true)
        #expect(healthyReport.executionMode == .permissionHost)
        #expect(healthyReport.signatureKind == .localCertificate)
        #expect(healthyReport.phoneNumberMetadataReady == true)
        #expect(healthyReport.bundledSkills == ["photos"])
        #expect(healthyReport.version == SmithCore.version)
        #expect(healthyReport.commit == SmithCore.buildCommit)
        #expect(healthyReport.remediations.isEmpty)

        let degradedSnapshot = SystemSnapshot(
            bundleIdentifier: nil,
            appBundlePath: nil,
            executionMode: .direct,
            signatureKind: .adhoc,
            signingIdentity: nil,
            entitlements: [],
            permissions: PermissionSummary(
                contacts: .notDetermined,
                fullDiskAccess: .denied,
                accessibility: .denied,
                automation: .onDemand
            ),
            phoneNumberMetadataReady: true,
            bundledSkills: []
        )
        let degradedEnv = FixtureSystemEnvironment(snapshot: degradedSnapshot, isInteractiveTTY: true)
        let degradedReport = try DoctorService(environment: degradedEnv).evaluate(executionMode: .direct)

        #expect(degradedEnv.requestContactsCallCount == 0 && degradedEnv.requestAccessibilityCallCount == 0)
        #expect(degradedReport.healthy == false)
        #expect(degradedReport.executionMode == .direct)
        #expect(degradedReport.signatureKind == .adhoc)
        #expect(!degradedReport.remediations.isEmpty)
    }

    @Test("Authorize requests Contacts in interactive TTY and returns before/after summary plus manual steps")
    func authorizePromptsInInteractiveTTYAndListsManualSteps() async throws {
        let initialSnapshot = SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: ["com.apple.security.personal-information.addressbook"],
            permissions: PermissionSummary(
                contacts: .notDetermined,
                fullDiskAccess: .denied,
                accessibility: .denied,
                automation: .onDemand
            ),
            phoneNumberMetadataReady: true,
            bundledSkills: ["photos"]
        )
        let env = FixtureSystemEnvironment(
            snapshot: initialSnapshot,
            isInteractiveTTY: true,
            contactsAfterPrompt: .granted,
            accessibilityAfterPrompt: .granted
        )
        let report = try await AuthorizeService(environment: env).authorize(executionMode: .permissionHost)

        #expect(env.requestContactsCallCount == 1)
        #expect(report.prompted.contains("contacts"))
        #expect(env.requestAccessibilityCallCount == 1)
        #expect(report.prompted.contains("accessibility"))
        #expect(report.permissions.accessibility == .granted)
        #expect(report.permissions.contacts == .granted)
        #expect(report.newlyGranted.contains("contacts"))
        #expect(report.newlyGranted.contains("accessibility"))
        #expect(report.isOk == false)
        #expect(!report.manualSteps.isEmpty)
    }

    @Test("Authorize refuses immediately with exit 4 structured error in unattended non-TTY environments")
    func authorizeRefusesInNonTTYWithoutPrompting() async {
        let snapshot = SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: [],
            permissions: PermissionSummary(
                contacts: .notDetermined,
                fullDiskAccess: .denied,
                accessibility: .denied,
                automation: .onDemand
            ),
            phoneNumberMetadataReady: true,
            bundledSkills: []
        )
        let env = FixtureSystemEnvironment(snapshot: snapshot, isInteractiveTTY: false)

        do {
            _ = try await AuthorizeService(environment: env).authorize(executionMode: .permissionHost)
            Issue.record("Expected non-TTY authorize to fail with exit 4")
        } catch let error as SmithError {
            #expect(env.requestContactsCallCount == 0)
            #expect(env.requestAccessibilityCallCount == 0)
            #expect(error.exitCode == .permissionOrGuardBlocked)
            #expect(error.code == "interactive_tty_required")
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @Test("CLI wires doctor and authorize through Permission Host by default and honors --direct")
    func cliDoctorAndAuthorizeEndToEnd() async throws {
        let binaryURL = try await DoctorCLITestRunner.locateCobbleExecutable()

        let directRun = try await DoctorCLITestRunner.run(
            executable: binaryURL,
            arguments: ["doctor", "--direct"]
        )
        #expect(directRun.exitCode == 0)
        let directJSON = try JSONSerialization.jsonObject(
            with: Data(directRun.stdout.utf8)
        ) as? [String: Any]
        #expect(directJSON?["meta"] == nil && directJSON?["results"] == nil)
        #expect(directJSON?["executionMode"] as? String == "direct")
        #expect(directJSON?["version"] as? String == SmithCore.version)
        #expect(directJSON?["phoneNumberMetadataReady"] as? Bool == true)
        let directML = directJSON?["ml"] as? [String: Any]
        #expect(directML?["versionMatches"] is Bool && directML?["listener"] is [String: Any])

        let missingHomeURL = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-missing-doc-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: missingHomeURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: missingHomeURL) }
        let missingHostEnv = [
            "HOME": missingHomeURL.path,
            "COBBLE_APP_BUNDLE": "/tmp/nonexistent-\(UUID().uuidString)/Cobblesmith.app"
        ]
        let missingHostRun = try await DoctorCLITestRunner.run(
            executable: binaryURL,
            arguments: ["doctor"],
            environment: missingHostEnv
        )
        #expect(missingHostRun.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        let missingHostJSON = try JSONSerialization.jsonObject(
            with: Data(missingHostRun.stdout.utf8)
        ) as? [String: Any]
        let missingErr = missingHostJSON?["error"] as? [String: Any]
        #expect(missingErr?["code"] as? String == "permission_host_missing")

        let nonTTYAuthorizeRun = try await DoctorCLITestRunner.run(
            executable: binaryURL,
            arguments: ["authorize", "--direct"]
        )
        #expect(nonTTYAuthorizeRun.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        let authErrJSON = try JSONSerialization.jsonObject(
            with: Data(nonTTYAuthorizeRun.stdout.utf8)
        ) as? [String: Any]
        let authErr = authErrJSON?["error"] as? [String: Any]
        #expect(authErr?["code"] as? String == "interactive_tty_required")
    }
}

private enum DoctorCLITestRunner {
    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func locateCobbleExecutable() async throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/cobble"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/cobble")
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        _ = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--product", "cobble"], workingDirectory: repoRoot
        )
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw SmithError(code: "binary_not_found", message: "Built cobble binary not found.")
    }

    static func run(
        executable: URL,
        arguments: [String],
        environment: [String: String] = [:]
    ) async throws -> TestProcessOutput {
        try await TestProcess.run(
            executable: executable, arguments: arguments,
            environment: ProcessInfo.processInfo.environment.merging(environment) { _, new in new },
            standardInput: .nullDevice
        )
    }
}
