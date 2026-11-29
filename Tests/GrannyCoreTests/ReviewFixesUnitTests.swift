import Foundation
import GrannyCore
import Synchronization
import Testing

@Suite("Review and Verifier Regression Fixes")
struct ReviewFixesUnitTests {
    @Test("PhoneNumberKit metadata loader resolves Contents/Resources without Bundle.module trap")
    func phoneNumberMetadataResolvesFromAppContentsResources() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-pnk-bundle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let emptyApp = tempRoot.appendingPathComponent("Empty.app", isDirectory: true)
        try FileManager.default.createDirectory(
            at: emptyApp.appendingPathComponent("Contents/Resources", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
        <key>CFBundleIdentifier</key><string>dev.grannyswift.Empty</string>
        </dict></plist>
        """.utf8).write(to: emptyApp.appendingPathComponent("Contents/Info.plist"))

        let emptyBundle = try #require(Bundle(url: emptyApp))
        #expect(
            GrannyCore.canParseSamplePhoneNumber(
                "+14155552671",
                in: emptyBundle,
                allowModuleFallback: false
            ) == nil
        )
    }

    @Test("GrannyConfigLoader and PermissionHostContext honor HOME environment variable")
    func configLoaderAndPermissionHostContextHonorHomeEnv() throws {
        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-env-home-\(UUID().uuidString)", isDirectory: true)
        let configDir = tempHome.appendingPathComponent(".config/granny", isDirectory: true)
        let appDir = tempHome.appendingPathComponent("Applications/Granny.app", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let env = ["HOME": tempHome.path]
        let resolvedConfigURL = GrannyConfigLoader.defaultURL(environment: env)
        #expect(
            resolvedConfigURL.standardizedFileURL.path
                == configDir.appendingPathComponent("config.json").standardizedFileURL.path
        )

        let context = PermissionHostContext.current(
            environment: env,
            arguments: ["granny", "doctor"],
            bundleURL: tempHome
        )
        #expect(context.installedAppBundleURL?.standardizedFileURL.path == appDir.standardizedFileURL.path)
    }

    @Test("Streaming trampoline propagates child non-zero exit code even when launcher returns 0")
    func streamingTrampolinePropagatesChildExitCodeOverLaunchServices() throws {
        let tempApp = URL(fileURLWithPath: "/tmp/Granny.app")
        let launcher = LivePermissionHostLauncher { _, arguments in
            let code = PermissionHostTrampolineChild.handleIfTrampolined(arguments: arguments) { _, _ in
                throw GrannyError(
                    code: "interactive_tty_required",
                    message: "Interactive TTY required.",
                    exitCode: .permissionOrGuardBlocked
                )
            }
            #expect(code == 4)
            let openStub = Process()
            openStub.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            try openStub.run()
            return openStub
        }

        let streamedLines = Mutex<[String]>([])
        let status = try launcher.runStreaming(
            appBundleURL: tempApp,
            arguments: ["authorize"],
            onLine: { line in streamedLines.withLock { $0.append(line) } },
            shouldTerminate: nil
        )
        #expect(status == GrannyExitCode.permissionOrGuardBlocked.rawValue)
        let lines = streamedLines.withLock { $0 }
        #expect(lines.first?.contains("interactive_tty_required") == true)
    }

    @Test("One-shot trampoline records child PID for signal teardown")
    func oneShotTrampolinePassesAndWritesChildPID() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-oneshot-pid-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sawPIDFlag = Mutex(false)
        let launcher = LivePermissionHostLauncher { _, arguments in
            sawPIDFlag.withLock { $0 = arguments.contains("--_granny-trampoline-pid") }
            _ = PermissionHostTrampolineChild.handleIfTrampolined(arguments: arguments) { _, _ in
                PermissionHostOneShotResult(exitCode: 0, stdout: Data("{}\n".utf8), stderr: Data())
            }
            let openStub = Process()
            openStub.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            try openStub.run()
            return openStub
        }

        let res = try launcher.runOneShot(appBundleURL: tempRoot, arguments: ["doctor"])
        #expect(sawPIDFlag.withLock { $0 })
        #expect(res.exitCode == 0)
    }

    @Test("ContactResolver indexes display-name, given/family-name, and nickname tokens")
    func contactResolverIndexesFullNameAndNicknameTokens() throws {
        let store = FixtureContactStore(
            status: .granted,
            cards: [
                ContactCard(
                    id: "card-mary",
                    displayName: "Mary Jane Watson",
                    givenName: "Mary Jane",
                    familyName: "Watson",
                    nickname: "Captain Ace",
                    phoneHandles: ["+14155552671"]
                ),
                ContactCard(
                    id: "card-hidden",
                    displayName: "Hidden Person",
                    phoneHandles: ["+14155552672"]
                )
            ]
        )
        let resolver = ContactResolver(store: store)

        #expect(try resolver.resolveByName("Mary").id == "card-mary")
        #expect(try resolver.resolveByName("Ace").id == "card-mary")
        #expect(try resolver.resolveByName("Hidden").id == "card-hidden")
    }

    @Test("CLI emits structured {error} JSON on validation errors and honors --no-direct over config.json")
    func cliValidationErrorEnvelopeAndNoDirectOverride() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let binaryURL = try Self.locateBinary(repoRoot: repoRoot)

        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-cli-override-\(UUID().uuidString)", isDirectory: true)
        let configDir = tempHome.appendingPathComponent(".config/granny", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let badFlag = try Self.runCLI(binary: binaryURL, args: ["--unknown-flag"], home: tempHome)
        #expect(badFlag.exitCode == GrannyExitCode.usageError.rawValue)
        let badJSON = try JSONSerialization.jsonObject(with: Data(badFlag.stdout.utf8)) as? [String: Any]
        #expect((badJSON?["error"] as? [String: Any])?["code"] as? String == "usage_error")

        try Data(#"{"direct": true}"#.utf8).write(to: configDir.appendingPathComponent("config.json"))
        let noDirectRun = try Self.runCLI(
            binary: binaryURL,
            args: ["doctor", "--no-direct"],
            home: tempHome,
            extraEnv: ["GRANNY_APP_BUNDLE": tempHome.appendingPathComponent("Missing.app").path]
        )
        #expect(noDirectRun.exitCode == GrannyExitCode.permissionOrGuardBlocked.rawValue)
        let noDirectJSON = try JSONSerialization.jsonObject(with: Data(noDirectRun.stdout.utf8)) as? [String: Any]
        #expect((noDirectJSON?["error"] as? [String: Any])?["code"] as? String == "permission_host_missing")
    }

    private static func locateBinary(repoRoot: URL) throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/granny"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/granny")
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw GrannyError(code: "missing_binary", message: "granny debug binary not found")
    }

    private static func runCLI(
        binary: URL,
        args: [String],
        home: URL,
        extraEnv: [String: String] = [:]
    ) throws -> (exitCode: Int32, stdout: String) {
        let proc = Process()
        proc.executableURL = binary
        proc.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        for (key, val) in extraEnv { env[key] = val }
        proc.environment = env
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        return (proc.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}
