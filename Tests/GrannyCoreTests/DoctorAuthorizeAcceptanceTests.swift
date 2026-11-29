import Foundation
import GrannyCore
import Testing

@Suite("DoctorAuthorize Acceptance")
struct DoctorAuthorizeAcceptanceTests {
    @Test("Doctor is strictly read-only, never prompts, and reports healthy vs degraded remediation")
    func doctorReportsReadOnlyDiagnosticsWithoutPrompting() throws {
        let healthySnapshot = SystemSnapshot(
            bundleIdentifier: "dev.grannyswift.Granny",
            appBundlePath: "/Applications/Granny.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "GrannySwift Local Code Signing",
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
        #expect(healthyReport.version == GrannyCore.version)
        #expect(healthyReport.commit == GrannyCore.buildCommit)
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
    func authorizePromptsInInteractiveTTYAndListsManualSteps() throws {
        let initialSnapshot = SystemSnapshot(
            bundleIdentifier: "dev.grannyswift.Granny",
            appBundlePath: "/Applications/Granny.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "GrannySwift Local Code Signing",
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
            contactsAfterPrompt: .granted
        )
        let report = try AuthorizeService(environment: env).authorize(executionMode: .permissionHost)

        #expect(env.requestContactsCallCount == 1)
        #expect(report.contactsPrompted == true)
        #expect(env.requestAccessibilityCallCount == 1)
        #expect(report.accessibilityPrompted == true)
        #expect(report.after.accessibility == .granted)
        #expect(report.before.contacts == .notDetermined)
        #expect(report.after.contacts == .granted)
        #expect(!report.manualSteps.isEmpty)
    }

    @Test("Authorize refuses immediately with exit 4 structured error in unattended non-TTY environments")
    func authorizeRefusesInNonTTYWithoutPrompting() {
        let snapshot = SystemSnapshot(
            bundleIdentifier: "dev.grannyswift.Granny",
            appBundlePath: "/Applications/Granny.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "GrannySwift Local Code Signing",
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
            _ = try AuthorizeService(environment: env).authorize(executionMode: .permissionHost)
            Issue.record("Expected non-TTY authorize to fail with exit 4")
        } catch let error as GrannyError {
            #expect(env.requestContactsCallCount == 0)
            #expect(env.requestAccessibilityCallCount == 0)
            #expect(error.exitCode == .permissionOrGuardBlocked)
            #expect(error.code == "interactive_tty_required")
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @Test("CLI wires doctor and authorize through Permission Host by default and honors --direct")
    func cliDoctorAndAuthorizeEndToEnd() throws {
        let binaryURL = try DoctorCLITestRunner.locateGrannyExecutable()

        let directRun = try DoctorCLITestRunner.run(
            executable: binaryURL,
            arguments: ["doctor", "--direct"]
        )
        #expect(directRun.exitCode == 0)
        let directJSON = try JSONSerialization.jsonObject(
            with: Data(directRun.stdout.utf8)
        ) as? [String: Any]
        let meta = directJSON?["meta"] as? [String: Any]
        let results = directJSON?["results"] as? [[String: Any]]
        #expect(meta?["command"] as? String == "doctor")
        #expect(results?.first?["executionMode"] as? String == "direct")
        #expect(results?.first?["version"] as? String == GrannyCore.version)
        #expect(results?.first?["phoneNumberMetadataReady"] as? Bool == true)

        let missingHostEnv = ["GRANNY_APP_BUNDLE": "/tmp/nonexistent-\(UUID().uuidString)/Granny.app"]
        let missingHostRun = try DoctorCLITestRunner.run(
            executable: binaryURL,
            arguments: ["doctor"],
            environment: missingHostEnv
        )
        #expect(missingHostRun.exitCode == GrannyExitCode.permissionOrGuardBlocked.rawValue)
        let missingHostJSON = try JSONSerialization.jsonObject(
            with: Data(missingHostRun.stdout.utf8)
        ) as? [String: Any]
        let missingErr = missingHostJSON?["error"] as? [String: Any]
        #expect(missingErr?["code"] as? String == "permission_host_missing")

        let nonTTYAuthorizeRun = try DoctorCLITestRunner.run(
            executable: binaryURL,
            arguments: ["authorize", "--direct"]
        )
        #expect(nonTTYAuthorizeRun.exitCode == GrannyExitCode.permissionOrGuardBlocked.rawValue)
        let authErrJSON = try JSONSerialization.jsonObject(
            with: Data(nonTTYAuthorizeRun.stdout.utf8)
        ) as? [String: Any]
        let authErr = authErrJSON?["error"] as? [String: Any]
        #expect(authErr?["code"] as? String == "interactive_tty_required")
    }
}

private enum DoctorCLITestRunner {
    struct Output {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func locateGrannyExecutable() throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/granny"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/granny")
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["swift", "build", "--product", "granny"]
        proc.currentDirectoryURL = repoRoot
        try proc.run()
        proc.waitUntilExit()
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw GrannyError(code: "binary_not_found", message: "Built granny binary not found.")
    }

    static func run(
        executable: URL,
        arguments: [String],
        environment: [String: String] = [:]
    ) throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var mergedEnv = ProcessInfo.processInfo.environment
        for (key, value) in environment {
            mergedEnv[key] = value
        }
        process.environment = mergedEnv

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try stdinPipe.fileHandleForWriting.close()

        try process.run()
        process.waitUntilExit()

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        return Output(
            exitCode: process.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }
}
