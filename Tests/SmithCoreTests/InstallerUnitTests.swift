import Foundation
import SmithTestSupport
import Testing

@Suite("Installer Unit Tests")
struct InstallerUnitTests {
    @Test("Preflight explains unsupported platforms and unavailable build tools", arguments: [
        ["uname", "echo Linux", "Apple silicon"],
        ["uname", "[ \"$1\" = -s ] && echo Darwin || echo x86_64", "Apple silicon"],
        ["sw_vers", "echo 26.9.0", "macOS 27"],
        ["xcrun", "exit 1", "macOS 27 SDK"],
        ["xcrun", "echo 26.2", "macOS 27 SDK"],
        ["swift", "echo 'Apple Swift version 6.3.9'", "Swift 6.4"],
        ["swift", "if [ \"$1\" = --version ]; then echo 'Apple Swift version 6.4'; else kill -ABRT $$; fi",
         "swift build --version"]
    ])
    func preflight(failure: [String]) async throws {
        let fixture = try InstallerFixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        try fixture.stubPreflight()
        try fixture.stub(failure[0], failure[1])
        let result = try await fixture.install(["--sign-identity", "-"])
        #expect(result.exitCode != 0)
        #expect(result.stdout.contains(failure[2]))
        #expect(!result.stdout.contains("Abort trap"))
    }

    @Test("First run imports an untrusted code signing identity into the selected keychain")
    func firstRunCertificate() async throws {
        let fixture = try InstallerFixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        try fixture.stubPreflight()
        let keychain = fixture.home.appendingPathComponent("test.keychain-db").path
        let created = try await fixture.run(
            "/usr/bin/security", ["create-keychain", "-p", "fixture-password", keychain]
        )
        try #require(created.exitCode == 0, Comment(rawValue: created.stdout))
        do {
            let result = try await fixture.install([])
            #expect(result.exitCode != 0)
            #expect(result.stdout.contains("Code Signing to Always Trust"))
            #expect(result.stdout.contains("re-run scripts/install-macos.sh"))

            let identities = try await fixture.run(
                "/usr/bin/security", ["find-identity", "-p", "codesigning", keychain]
            )
            #expect(identities.exitCode == 0)
            #expect(identities.stdout.contains("Cobblesmith Local Code Signing"))
            #expect(identities.stdout.contains("0 valid identities found"))
        } catch {
            _ = try? await fixture.run("/usr/bin/security", ["delete-keychain", keychain])
            throw error
        }
        _ = try? await fixture.run("/usr/bin/security", ["delete-keychain", keychain])
    }

    @Test("Developer ID installs sign app/CLI with runtime+timestamp+entitlements and cobble-ml without entitlements")
    func developerIDSigning() async throws {
        let fixture = try InstallerFixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        try fixture.stubPreflight()
        try fixture.stubSigningBinaries()
        let identity = "Developer ID Application: Example Signing"
        let result = try await fixture.install(
            ["--sign-identity", identity, "--no-link-skills"],
            extraEnvironment: ["COBBLE_PREBUILT_BIN_DIR": fixture.tools.path, "COBBLE_SIGN_IDENTITY": "-"]
        )
        #expect(result.exitCode == 0, Comment(rawValue: result.stdout))
        try fixture.assertSignedCalls(identity: identity, expectTimestamp: true)
    }

    @Test("Local cert installs sign app/CLI with runtime+entitlements and cobble-ml with runtime only")
    func localCertificateSigning() async throws {
        let fixture = try InstallerFixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        try fixture.stubPreflight()
        try fixture.stubSigningBinaries()
        let keychain = fixture.home.appendingPathComponent("test.keychain-db").path
        let identity = "Cobblesmith Local Code Signing"
        let patchedScript = fixture.home.appendingPathComponent("install-local-cert.sh")
        let sourceScript = try String(
            contentsOf: InstallerFixture.repoRoot.appendingPathComponent("scripts/install-macos.sh"),
            encoding: .utf8
        )
        let stubbed = sourceScript
            .replacingOccurrences(of: "source_root=$(cd \"$(dirname \"$0\")/..\" && pwd -P)",
                                  with: "source_root=\"\(InstallerFixture.repoRoot.path)\"")
            .replacingOccurrences(of: "find_signing_identity ;;", with: ": ;;")
        try Data(stubbed.utf8).write(to: patchedScript)
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("COBBLE_") }
        environment["HOME"] = fixture.home.path
        environment["TMPDIR"] = fixture.home.path
        environment["PATH"] = fixture.tools.path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        environment["COBBLE_KEYCHAIN_PATH"] = keychain
        environment["COBBLE_PREBUILT_BIN_DIR"] = fixture.tools.path
        environment["COBBLE_SKIP_LAUNCHSERVICES_SMOKE"] = "1"
        let result = try await fixture.run(
            "/bin/bash", [patchedScript.path, "--sign-identity", identity, "--no-link-skills"],
            environment: environment
        )
        #expect(result.exitCode == 0, Comment(rawValue: result.stdout))
        try fixture.assertSignedCalls(identity: identity, expectTimestamp: false)
    }

    @Test("Listener upgrades cover every build mode and launchd state",
          arguments: ["signed", "adhoc", "no-ml"], ["running", "idle", "unloaded"])
    func listenerUpgrade(mode: String, state: String) async throws {
        let fixture = try InstallerFixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        try fixture.stubPreflight()
        try fixture.stubSigningBinaries()
        try fixture.stub("launchctl", """
            echo "$1" >> "$HOME/job-actions"
            if [[ "$1" == print ]]; then
                [[ "$JOB_STATE" != unloaded ]] || exit 113
                [[ "$JOB_STATE" != running ]] || echo 'pid = 4242'
            fi
            """)
        try fixture.stub("cobble", """
            if [[ "$1" == ml ]]; then echo "$*" >> "$HOME/job-actions"; fi
            """)
        let plist = fixture.home.appendingPathComponent("Library/LaunchAgents/dev.cobblesmith.model-listener.plist")
        let folder = plist.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("old job".utf8).write(to: plist)
        let signed = mode == "signed"
        let identity = signed ? "Developer ID Application: Example Signing" : "-"
        let result = try await fixture.install(
            ["--sign-identity", identity, "--no-link-skills"] + (mode == "no-ml" ? ["--no-ml"] : []),
            extraEnvironment: ["COBBLE_PREBUILT_BIN_DIR": fixture.tools.path, "JOB_STATE": state]
        )
        #expect(result.exitCode == 0, Comment(rawValue: result.stdout))
        let actions = try String(contentsOf: fixture.home.appendingPathComponent("job-actions"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        let expected = signed ? [state == "unloaded" ? "ml listener install --plist-only" : "ml listener install"]
            : (state == "unloaded" ? [] : ["bootout"])
        #expect(actions == ["print"] + expected)
        #expect(FileManager.default.fileExists(atPath: plist.path) == signed)
    }

    @Test("--help succeeds without checking for macOS tools")
    func help() async throws {
        let fixture = try InstallerFixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        try fixture.stub("uname", "exit 99")
        let result = try await fixture.install(["--help"])
        #expect(result.exitCode == 0)
        #expect(result.stdout.contains("--no-link-skills"))
        #expect(result.stdout.contains("--sign-identity"))
    }
}

private struct InstallerFixture {
    let home = FileManager.default.temporaryDirectory
        .appendingPathComponent("cobble-installer-test-\(UUID().uuidString)")
    var tools: URL { home.appendingPathComponent("tools") }

    init() throws {
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    }

    func stubPreflight() throws {
        try stub("uname", "[ \"$1\" = -s ] && echo Darwin || echo arm64")
        try stub("sw_vers", "echo 27.0")
        try stub("xcrun", "echo 27.0")
        try stub("swift", "echo 'Apple Swift version 6.4'")
    }

    func stub(_ name: String, _ body: String) throws {
        let url = tools.appendingPathComponent(name)
        try Data(("#!/bin/bash\n" + body + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    func stubSigningBinaries() throws {
        try stub("cobble", "exit 0")
        try stub("cobble-ml", "exit 0")
        try stub("codesign", """
            { printf '<call>\\n'; printf '%s\\n' "$@"; } >> "$HOME/signing-arguments"
            """)
        try FileManager.default.createDirectory(
            at: tools.appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle"),
            withIntermediateDirectories: true
        )
    }

    func assertSignedCalls(identity: String, expectTimestamp: Bool) throws {
        let signingLog = home.appendingPathComponent("signing-arguments")
        let calls = try String(contentsOf: signingLog, encoding: .utf8)
            .components(separatedBy: "<call>\n").dropFirst().map { $0.split(separator: "\n") }
        #expect(calls.count == 3)
        let entitlements = Self.repoRoot.appendingPathComponent("Packaging/Cobblesmith.entitlements").path
        let keychain = home.appendingPathComponent("test.keychain-db").path
        let appCall = try #require(calls.first { $0.last?.hasSuffix("/Cobblesmith.app") == true })
        let cliCall = try #require(calls.first { $0.last?.hasSuffix("/current/cobble") == true })
        let mlCall = try #require(calls.first { $0.last?.hasSuffix("/current/cobble-ml") == true })
        for call in [appCall, cliCall] {
            #expect(call.contains("--force") && call.contains("--timestamp") == expectTimestamp)
            #expect(call.containsOption("--options", value: "runtime"))
            #expect(call.containsOption("--sign", value: identity))
            #expect(call.containsOption("--entitlements", value: entitlements))
            #expect(call.containsOption("--keychain", value: keychain))
        }
        #expect(mlCall.contains("--force") && mlCall.contains("--timestamp") == expectTimestamp)
        #expect(mlCall.containsOption("--options", value: "runtime"))
        #expect(mlCall.containsOption("--sign", value: identity))
        #expect(!mlCall.contains("--entitlements"))
        #expect(mlCall.containsOption("--keychain", value: keychain))
    }

    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func install(_ args: [String], extraEnvironment: [String: String] = [:]) async throws -> TestProcessOutput {
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("COBBLE_") }
        environment["HOME"] = home.path
        environment["TMPDIR"] = home.path
        environment["PATH"] = tools.path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        environment["COBBLE_KEYCHAIN_PATH"] = home.appendingPathComponent("test.keychain-db").path
        environment["COBBLE_SKIP_LAUNCHSERVICES_SMOKE"] = "1"
        let script = Self.repoRoot.appendingPathComponent("scripts/install-macos.sh")
        return try await run(
            "/bin/bash", [script.path] + args, environment: environment.merging(extraEnvironment) { _, new in new }
        )
    }

    func run(
        _ executable: String, _ args: [String], environment: [String: String]? = nil
    ) async throws -> TestProcessOutput {
        try await TestProcess.run(
            executable: URL(fileURLWithPath: executable), arguments: args,
            environment: environment, mergeStandardError: true
        )
    }
}

private extension Array where Element == Substring {
    func containsOption(_ option: String, value: String) -> Bool {
        zip(self, dropFirst()).contains { $0 == option && $1 == value }
    }
}
