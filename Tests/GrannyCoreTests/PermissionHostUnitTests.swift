import Darwin
import Foundation
import GrannyCore
import Testing

@Suite("PermissionHost Unit Tests")
struct PermissionHostUnitTests {
    @Test("Context detects the Permission Host from bundle, executable path, environment, or trampoline arguments")
    func contextDetectsPermissionHost() {
        let home = URL(fileURLWithPath: "/tmp/granny-unit-home", isDirectory: true)
        let plainBundle = URL(fileURLWithPath: "/tmp/granny-unit/bin", isDirectory: true)
        func inside(_ environment: [String: String], _ arguments: [String], _ bundle: URL) -> Bool {
            PermissionHostContext.current(
                environment: environment,
                arguments: arguments,
                bundleURL: bundle,
                homeDirectoryURL: home
            ).isRunningInsidePermissionHost
        }

        #expect(!inside([:], ["/tmp/granny-unit/bin/granny", "doctor"], plainBundle))
        #expect(inside([:], ["granny"], URL(fileURLWithPath: "/tmp/granny-unit/Granny.app", isDirectory: true)))
        #expect(inside([:], ["/tmp/granny-unit/Granny.app/Contents/MacOS/granny"], plainBundle))
        #expect(inside(["GRANNY_IN_PERMISSION_HOST": "1"], ["granny"], plainBundle))
        #expect(!inside(["GRANNY_IN_PERMISSION_HOST": "0"], ["granny"], plainBundle))
        #expect(inside([:], ["granny", "doctor", "--_granny-trampoline-exit", "/tmp/x"], plainBundle))
    }

    @Test("Context resolves the installed bundle from GRANNY_APP_BUNDLE, then the home Applications folder")
    func contextResolvesInstalledBundle() throws {
        let home = try Fixture.makeTempRoot("home")
        defer { try? FileManager.default.removeItem(at: home) }
        let homeApp = home.appendingPathComponent("Applications/Granny.app", isDirectory: true)
        let systemApp = URL(fileURLWithPath: "/Applications/Granny.app", isDirectory: true)
        func resolved(_ environment: [String: String]) -> String? {
            PermissionHostContext.current(
                environment: environment,
                arguments: ["granny"],
                bundleURL: home,
                homeDirectoryURL: home
            ).installedAppBundleURL?.standardizedFileURL.path
        }

        #expect(resolved(["GRANNY_APP_BUNDLE": "/tmp/granny-unit/Custom.app"]) == "/tmp/granny-unit/Custom.app")

        if !FileManager.default.fileExists(atPath: systemApp.path) {
            #expect(resolved([:]) == homeApp.standardizedFileURL.path)
        }

        try FileManager.default.createDirectory(at: homeApp, withIntermediateDirectories: true)
        #expect(resolved([:]) == homeApp.standardizedFileURL.path)
    }

    @Test("Untrampolined arguments are left for the normal CLI path")
    func childIgnoresPlainArguments() {
        var executed = false
        let code = PermissionHostTrampolineChild.handleIfTrampolined(arguments: ["doctor", "--direct"]) { _, _ in
            executed = true
            return PermissionHostOneShotResult(exitCode: 0, stdout: Data(), stderr: Data())
        }
        #expect(code == nil && !executed)
    }

    @Test("One-shot child strips trampoline flags and writes stdout, stderr, and exit status files")
    func childWritesOneShotFiles() throws {
        let root = try Fixture.makeTempRoot("child-oneshot")
        defer { try? FileManager.default.removeItem(at: root) }
        let (paths, flags) = Fixture.oneShotFlags(in: root)
        var received: [String] = []

        let code = PermissionHostTrampolineChild.handleIfTrampolined(
            arguments: ["contacts", "find", "sample"] + flags
        ) { arguments, emit in
            received = arguments
            emit(#"{"event":"early"}"#)
            return PermissionHostOneShotResult(
                exitCode: 3,
                stdout: Data("{\"results\":[]}\n".utf8),
                stderr: Data("note\n".utf8)
            )
        }

        #expect(code == 3 && received == ["contacts", "find", "sample"])
        #expect(try String(contentsOfFile: paths[0], encoding: .utf8) == "{\"event\":\"early\"}\n{\"results\":[]}\n")
        #expect(try String(contentsOfFile: paths[1], encoding: .utf8) == "note\n")
        #expect(try String(contentsOfFile: paths[2], encoding: .utf8) == "3\n")
    }

    @Test("One-shot child reports a thrown GrannyError as an error envelope with its exit code")
    func childWritesErrorEnvelope() throws {
        let root = try Fixture.makeTempRoot("child-error")
        defer { try? FileManager.default.removeItem(at: root) }
        let (paths, flags) = Fixture.oneShotFlags(in: root)

        let code = PermissionHostTrampolineChild.handleIfTrampolined(arguments: ["doctor"] + flags) { _, _ in
            throw GrannyError(code: "not_found", message: "No match.", exitCode: .notFound)
        }

        #expect(code == 3)
        let stdout = try Data(contentsOf: URL(fileURLWithPath: paths[0]))
        let raw = try JSONSerialization.jsonObject(with: stdout) as? [String: Any]
        #expect((raw?["error"] as? [String: Any])?["code"] as? String == "not_found")
        #expect(stdout.last == UInt8(ascii: "\n"))
        #expect(try String(contentsOfFile: paths[2], encoding: .utf8) == "3\n")
    }

    @Test("Streaming child records its PID and writes each emitted line to the stream path")
    func childWritesStreamLinesAndPID() throws {
        let root = try Fixture.makeTempRoot("child-stream")
        defer { try? FileManager.default.removeItem(at: root) }
        let streamPath = root.appendingPathComponent("stream").path
        let pidPath = root.appendingPathComponent("pid").path
        #expect(FileManager.default.createFile(atPath: streamPath, contents: nil))
        var received: [String] = []

        let code = PermissionHostTrampolineChild.handleIfTrampolined(
            arguments: [
                "messages", "watch",
                "--_granny-trampoline-stream", streamPath,
                "--_granny-trampoline-pid", pidPath
            ]
        ) { arguments, emit in
            received = arguments
            emit(#"{"event":"ready"}"#)
            emit(#"{"event":"message","rowId":2}"#)
            return PermissionHostOneShotResult(exitCode: 0, stdout: Data(), stderr: Data())
        }

        #expect(code == 0 && received == ["messages", "watch"])
        #expect(
            try String(contentsOfFile: streamPath, encoding: .utf8)
                == "{\"event\":\"ready\"}\n{\"event\":\"message\",\"rowId\":2}\n"
        )
        #expect(try String(contentsOfFile: pidPath, encoding: .utf8) == "\(getpid())\n")
    }

    @Test("The --direct flag or config direct runs in-process; neither requires the Permission Host")
    func directFlagAndConfigPrecedence() throws {
        let launcher = RecordingLauncher()
        let dispatcher = PermissionHostDispatcher(launcher: launcher)
        let context = PermissionHostContext(isRunningInsidePermissionHost: false, installedAppBundleURL: nil)
        func ranInProcess(flag: Bool, config: Bool) throws -> Bool {
            var ran = false
            _ = try dispatcher.dispatchOneShot(
                request: PermissionHostRequest(
                    requirement: .requiresPermissionHost(.oneShot),
                    directFlag: flag,
                    config: GrannyConfig(direct: config),
                    context: context,
                    arguments: ["doctor"]
                )
            ) {
                ran = true
                return PermissionHostOneShotResult(exitCode: 0, stdout: Data(), stderr: Data())
            }
            return ran
        }

        #expect(try ranInProcess(flag: true, config: false))
        #expect(try ranInProcess(flag: false, config: true))
        #expect(try ranInProcess(flag: true, config: true))
        #expect(throws: GrannyError.self) { _ = try ranInProcess(flag: false, config: false) }
        #expect(launcher.calls.isEmpty)
    }

    @Test("Permissioned commands outside the bundle are delegated to the launcher with their arguments")
    func dispatcherDelegatesToLauncher() throws {
        let root = try Fixture.makeTempRoot("dispatch")
        defer { try? FileManager.default.removeItem(at: root) }
        let appURL = root.appendingPathComponent("Granny.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        let launcher = RecordingLauncher()
        let dispatcher = PermissionHostDispatcher(launcher: launcher)
        let context = PermissionHostContext(isRunningInsidePermissionHost: false, installedAppBundleURL: appURL)

        let result = try dispatcher.dispatchOneShot(
            request: PermissionHostRequest(
                requirement: .requiresPermissionHost(.oneShot),
                directFlag: false,
                context: context,
                arguments: ["doctor"]
            )
        ) {
            Issue.record("Should delegate to the launcher")
            return PermissionHostOneShotResult(exitCode: 0, stdout: Data(), stderr: Data())
        }
        #expect(result.exitCode == 6)

        let lines = LineCapture()
        let status = try dispatcher.dispatchStreaming(
            request: PermissionHostRequest(
                requirement: .requiresPermissionHost(.streaming),
                directFlag: false,
                context: context,
                arguments: ["messages", "watch"]
            ),
            onLine: { lines.append($0) },
            inProcess: { _ in
                Issue.record("Should delegate to the launcher")
                return 0
            }
        )
        #expect(status == 9 && lines.values == ["streamed"])
        #expect(launcher.calls == ["oneShot doctor", "streaming messages watch"])
    }
}

@Suite("PermissionHost Transport Unit Tests")
struct PermissionHostTransportUnitTests {
    private static let appURL = URL(fileURLWithPath: "/tmp/Granny.app")

    @Test("Transports create a private 0700 directory (and 0600 FIFO) and remove it when the spawner fails")
    func transportsCleanUpAfterSpawnError() throws {
        let capture = ArgumentCapture()
        let launcher = LivePermissionHostLauncher { _, arguments in
            capture.record(arguments)
            throw GrannyError(code: "spawn_failed", message: "invented spawn failure")
        }

        #expect(throws: GrannyError.self) {
            _ = try launcher.runOneShot(appBundleURL: Self.appURL, arguments: ["doctor"])
        }
        let oneShotDirectory = try #require(capture.directory(for: "--_granny-trampoline-stdout"))
        #expect(capture.arguments.first == "doctor")
        #expect(capture.permissions == 0o700)
        #expect(!FileManager.default.fileExists(atPath: oneShotDirectory.path))

        #expect(throws: GrannyError.self) {
            _ = try launcher.runStreaming(
                appBundleURL: Self.appURL,
                arguments: ["messages", "watch"],
                onLine: { _ in },
                shouldTerminate: nil
            )
        }
        let streamDirectory = try #require(capture.directory(for: "--_granny-trampoline-stream"))
        #expect(streamDirectory != oneShotDirectory)
        #expect(capture.permissions == 0o700)
        #expect(capture.streamMode == (S_IFIFO | 0o600))
        #expect(capture.directory(for: "--_granny-trampoline-pid") == streamDirectory)
        #expect(!FileManager.default.fileExists(atPath: streamDirectory.path))
    }

    @Test("One-shot transport fails with exit 5 and cleans up when the child records no exit status")
    func oneShotCleansUpAfterMissingExitStatus() throws {
        let capture = ArgumentCapture()
        let launcher = LivePermissionHostLauncher { _, arguments in
            capture.record(arguments)
            return try Fixture.spawn("/usr/bin/true", [])
        }

        do {
            _ = try launcher.runOneShot(appBundleURL: Self.appURL, arguments: ["doctor"])
            Issue.record("Expected a missing exit status error")
        } catch let error as GrannyError {
            #expect(error.exitCode == .runtimeOrUncertainFailure)
        }

        let directory = try #require(capture.directory(for: "--_granny-trampoline-exit"))
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test("Streaming cancellation terminates a silent child and removes the FIFO and directory")
    func streamingCleansUpAfterCancellation() throws {
        let capture = ArgumentCapture()
        let launcher = LivePermissionHostLauncher { _, arguments in
            capture.record(arguments)
            let process = try Fixture.spawn("/bin/sleep", ["30"])
            capture.record(process)
            return process
        }

        _ = try launcher.runStreaming(
            appBundleURL: Self.appURL,
            arguments: ["messages", "watch"],
            onLine: { _ in },
            shouldTerminate: { true }
        )

        let directory = try #require(capture.directory(for: "--_granny-trampoline-stream"))
        #expect(capture.process?.isRunning == false)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test("Streaming transport delivers UTF-8 lines and the exit status of a child that ends on its own")
    func streamingDeliversLinesAndExitStatus() throws {
        let lines = LineCapture()
        let launcher = LivePermissionHostLauncher { _, arguments in
            let fifo = arguments[(arguments.firstIndex(of: "--_granny-trampoline-stream") ?? 0) + 1]
            let script = "printf 'caf\\303\\251\\nsecond\\ntail' > \"$1\"; exit 7"
            return try Fixture.spawn("/bin/sh", ["-c", script, "sh", fifo])
        }

        let status = try launcher.runStreaming(
            appBundleURL: Self.appURL,
            arguments: ["messages", "watch"],
            onLine: { lines.append($0) },
            shouldTerminate: nil
        )

        #expect(status == 7)
        #expect(lines.values == ["caf\u{E9}", "second", "tail"])
    }

}

private enum Fixture {
    static func makeTempRoot(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-unit-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func spawn(_ executable: String, _ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        return process
    }

    static func oneShotFlags(in root: URL) -> (paths: [String], flags: [String]) {
        let paths = ["out", "err", "exit"].map { root.appendingPathComponent($0).path }
        let names = ["stdout", "stderr", "exit"].map { "--_granny-trampoline-" + $0 }
        return (paths, zip(names, paths).flatMap { [$0, $1] })
    }
}

private final class ArgumentCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var storedArguments: [String] = []
    private var storedPermissions: Int?
    private var storedStreamMode: mode_t?
    private var storedProcess: Process?

    var arguments: [String] { lock.withLock { storedArguments } }
    var permissions: Int? { lock.withLock { storedPermissions } }
    var streamMode: mode_t? { lock.withLock { storedStreamMode } }
    var process: Process? { lock.withLock { storedProcess } }
    /// Records the child arguments and inspects the transport directory while it still exists.
    func record(_ arguments: [String]) {
        lock.withLock { storedArguments = arguments }
        guard let directory = directory(for: "--_granny-trampoline-stream")
            ?? directory(for: "--_granny-trampoline-stdout") else { return }
        let attributes = try? FileManager.default.attributesOfItem(atPath: directory.path)
        var info = stat()
        let streamPath = value(for: "--_granny-trampoline-stream")
        let streamMode = streamPath.flatMap { stat($0, &info) == 0 ? info.st_mode : nil }
        lock.withLock {
            storedPermissions = (attributes?[.posixPermissions] as? NSNumber)?.intValue
            storedStreamMode = streamMode
        }
    }

    func record(_ process: Process) { lock.withLock { storedProcess = process } }
    func value(for flag: String) -> String? {
        let current = arguments
        guard let index = current.firstIndex(of: flag), index + 1 < current.count else { return nil }
        return current[index + 1]
    }

    func directory(for flag: String) -> URL? {
        value(for: flag).map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
    }
}

private final class LineCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var values: [String] { lock.withLock { storage } }
    func append(_ line: String) { lock.withLock { storage.append(line) } }
}

private final class RecordingLauncher: PermissionHostLauncher, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var calls: [String] { lock.withLock { storage } }
    func runOneShot(appBundleURL: URL, arguments: [String]) throws -> PermissionHostOneShotResult {
        lock.withLock { storage.append("oneShot " + arguments.joined(separator: " ")) }
        return PermissionHostOneShotResult(exitCode: 6, stdout: Data(), stderr: Data())
    }

    func runStreaming(
        appBundleURL: URL,
        arguments: [String],
        onLine: @escaping @Sendable (String) -> Void,
        shouldTerminate: (@Sendable () -> Bool)?
    ) throws -> Int32 {
        lock.withLock { storage.append("streaming " + arguments.joined(separator: " ")) }
        onLine("streamed")
        return 9
    }
}
