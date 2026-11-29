import Foundation
import Testing

@Suite("Installer Unit Tests")
struct InstallerUnitTests {
    @Test("Preflight explains unsupported platforms and unavailable build tools", arguments: [
        ["uname", "echo Linux", "Apple silicon"],
        ["uname", "[ \"$1\" = -s ] && echo Darwin || echo x86_64", "Apple silicon"],
        ["sw_vers", "echo 15.0.1", "macOS 15.1"],
        ["xcrun", "exit 1", "macOS SDK"],
        ["swift", "echo 'Apple Swift version 6.1.9'", "Swift 6.2"],
        ["swift", "if [ \"$1\" = --version ]; then echo 'Apple Swift version 6.2'; else kill -ABRT $$; fi",
         "swift build --version"]
    ])
    func preflight(failure: [String]) throws {
        let fixture = try InstallerFixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        try fixture.stubPreflight()
        try fixture.stub(failure[0], failure[1])
        let result = try fixture.install(["--sign-identity", "-"])
        #expect(result.status != 0)
        #expect(result.output.contains(failure[2]))
        #expect(!result.output.contains("Abort trap"))
    }

    @Test("First run imports an untrusted code signing identity into the selected keychain")
    func firstRunCertificate() throws {
        let fixture = try InstallerFixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        try fixture.stubPreflight()
        let keychain = fixture.home.appendingPathComponent("test.keychain-db").path
        let created = try fixture.run("/usr/bin/security", ["create-keychain", "-p", "fixture-password", keychain])
        try #require(created.status == 0, Comment(rawValue: created.output))
        defer { _ = try? fixture.run("/usr/bin/security", ["delete-keychain", keychain]) }

        let result = try fixture.install([])
        #expect(result.status != 0)
        #expect(result.output.contains("Code Signing to Always Trust"))
        #expect(result.output.contains("re-run scripts/install-macos.sh"))

        let identities = try fixture.run("/usr/bin/security", ["find-identity", "-p", "codesigning", keychain])
        #expect(identities.status == 0)
        #expect(identities.output.contains("GrannySwift Local Code Signing"))
        #expect(identities.output.contains("0 valid identities found"))
    }

    @Test("Developer ID installs sign both executables with hardened runtime, timestamp, and entitlements")
    func developerIDSigning() throws {
        let fixture = try InstallerFixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        try fixture.stubPreflight()
        try fixture.stub("granny", "exit 0")
        try fixture.stub("codesign", """
            { printf '<call>\\n'; printf '%s\\n' "$@"; } >> "$HOME/signing-arguments"
            """)
        try FileManager.default.createDirectory(
            at: fixture.tools.appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle"),
            withIntermediateDirectories: true
        )
        let identity = "Developer ID Application: Example Signing"
        let result = try fixture.install(
            ["--sign-identity", identity, "--no-link-skills"],
            extraEnvironment: ["GRANNY_PREBUILT_BIN_DIR": fixture.tools.path, "GRANNY_SIGN_IDENTITY": "-"]
        )
        #expect(result.status == 0, Comment(rawValue: result.output))
        let signingLog = fixture.home.appendingPathComponent("signing-arguments")
        let calls = try String(contentsOf: signingLog, encoding: .utf8)
            .components(separatedBy: "<call>\n").dropFirst().map { $0.split(separator: "\n") }
        #expect(calls.count == 2)
        #expect(calls.contains { $0.last?.hasSuffix("/Granny.app") == true })
        #expect(calls.contains { $0.last?.hasSuffix("/current/granny") == true })
        for call in calls {
            #expect(call.contains("--force"))
            #expect(call.contains("--timestamp"))
            #expect(call.containsOption("--options", value: "runtime"))
            #expect(call.containsOption("--sign", value: identity))
            #expect(call.containsOption("--entitlements", value: InstallerFixture.repoRoot
                .appendingPathComponent("Packaging/Granny.entitlements").path))
            #expect(call.containsOption("--keychain", value: fixture.home
                .appendingPathComponent("test.keychain-db").path))
        }
    }

    @Test("--help succeeds without checking for macOS tools")
    func help() throws {
        let fixture = try InstallerFixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        try fixture.stub("uname", "exit 99")
        let result = try fixture.install(["--help"])
        #expect(result.status == 0)
        #expect(result.output.contains("--no-link-skills"))
        #expect(result.output.contains("--sign-identity"))
    }
}

private struct InstallerFixture {
    let home = FileManager.default.temporaryDirectory
        .appendingPathComponent("granny-installer-test-\(UUID().uuidString)")
    var tools: URL { home.appendingPathComponent("tools") }

    init() throws {
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    }

    func stubPreflight() throws {
        try stub("uname", "[ \"$1\" = -s ] && echo Darwin || echo arm64")
        try stub("sw_vers", "echo 15.1")
        try stub("xcrun", "echo 15.1")
        try stub("swift", "echo 'Apple Swift version 6.2'")
    }

    func stub(_ name: String, _ body: String) throws {
        let url = tools.appendingPathComponent(name)
        try Data(("#!/bin/bash\n" + body + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func install(_ args: [String], extraEnvironment: [String: String] = [:]) throws -> RunOutput {
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GRANNY_") }
        environment["HOME"] = home.path
        environment["TMPDIR"] = home.path
        environment["PATH"] = tools.path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        environment["GRANNY_KEYCHAIN_PATH"] = home.appendingPathComponent("test.keychain-db").path
        environment["GRANNY_SKIP_LAUNCHSERVICES_SMOKE"] = "1"
        return try run("/bin/bash", [Self.repoRoot.appendingPathComponent("scripts/install-macos.sh").path] + args,
                       environment: environment.merging(extraEnvironment) { _, new in new })
    }

    func run(_ executable: String, _ args: [String], environment: [String: String]? = nil) throws -> RunOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return RunOutput(status: process.terminationStatus, output: String(bytes: output, encoding: .utf8) ?? "")
    }

    struct RunOutput {
        let status: Int32
        let output: String
    }
}

private extension Array where Element == Substring {
    func containsOption(_ option: String, value: String) -> Bool {
        zip(self, dropFirst()).contains { $0 == option && $1 == value }
    }
}
