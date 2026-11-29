import Darwin
import Foundation
import GrannyCore
import Testing

@Suite("PermissionHost Acceptance")
struct PermissionHostAcceptanceTests {
    private final class FakeLauncher: PermissionHostLauncher, @unchecked Sendable {
        private let lock = NSLock()
        var oneShotCalls: [(URL, [String])] = []
        var streamingCalls: [(URL, [String])] = []
        var cannedOneShot = PermissionHostOneShotResult(
            exitCode: 0,
            stdout: Data(#"{"meta":{"command":"doctor"},"results":[]}"#.utf8),
            stderr: Data("diag\n".utf8)
        )
        var cannedStreamingLines = [
            #"{"event":"ready","highWaterRowId":42}"#,
            #"{"event":"message","rowId":43}"#
        ]

        func runOneShot(appBundleURL: URL, arguments: [String]) throws -> PermissionHostOneShotResult {
            lock.lock()
            oneShotCalls.append((appBundleURL, arguments))
            let result = cannedOneShot
            lock.unlock()
            return result
        }

        func runStreaming(
            appBundleURL: URL,
            arguments: [String],
            onLine: @escaping @Sendable (String) -> Void,
            shouldTerminate: (@Sendable () -> Bool)?
        ) throws -> Int32 {
            lock.lock()
            streamingCalls.append((appBundleURL, arguments))
            let lines = cannedStreamingLines
            lock.unlock()
            for line in lines {
                onLine(line)
            }
            return 0
        }
    }

    @Test("Zero-permission commands, in-bundle runs, and --direct bypass LaunchServices completely")
    func zeroPermissionInBundleAndDirectBypassTrampoline() throws {
        let fake = FakeLauncher()
        let dispatcher = PermissionHostDispatcher(launcher: fake)
        let missingContext = PermissionHostContext(isRunningInsidePermissionHost: false, installedAppBundleURL: nil)

        var zeroRanInProcess = false
        let zeroResult = try dispatcher.dispatchOneShot(
            request: PermissionHostRequest(
                requirement: .zeroPermission,
                directFlag: false,
                context: missingContext,
                arguments: ["--version"]
            )
        ) {
            zeroRanInProcess = true
            return PermissionHostOneShotResult(exitCode: 0, stdout: Data("0.1.0\n".utf8), stderr: Data())
        }
        #expect(zeroRanInProcess)
        #expect(zeroResult.exitCode == 0)
        #expect(fake.oneShotCalls.isEmpty)

        var directRanInProcess = false
        _ = try dispatcher.dispatchOneShot(
            request: PermissionHostRequest(
                requirement: .requiresPermissionHost(.oneShot),
                directFlag: true,
                context: missingContext,
                arguments: ["doctor", "--direct"]
            )
        ) {
            directRanInProcess = true
            return PermissionHostOneShotResult(exitCode: 0, stdout: Data("{}".utf8), stderr: Data())
        }
        #expect(directRanInProcess)
        #expect(fake.oneShotCalls.isEmpty)

        let inBundleContext = PermissionHostContext(
            isRunningInsidePermissionHost: true,
            installedAppBundleURL: URL(fileURLWithPath: "/tmp/Granny.app")
        )
        var inBundleRanInProcess = false
        _ = try dispatcher.dispatchOneShot(
            request: PermissionHostRequest(
                requirement: .requiresPermissionHost(.oneShot),
                directFlag: false,
                context: inBundleContext,
                arguments: ["doctor"]
            )
        ) {
            inBundleRanInProcess = true
            return PermissionHostOneShotResult(exitCode: 0, stdout: Data("{}".utf8), stderr: Data())
        }
        #expect(inBundleRanInProcess)
        #expect(fake.oneShotCalls.isEmpty)
    }

    @Test("Missing Granny.app fails immediately with exit 4 structured error when trampoline is required")
    func missingGrannyAppFailsWithStructuredExit4Error() throws {
        let fake = FakeLauncher()
        let dispatcher = PermissionHostDispatcher(launcher: fake)
        let missingAppURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonexistent-\(UUID().uuidString)/Granny.app")
        let context = PermissionHostContext(
            isRunningInsidePermissionHost: false,
            installedAppBundleURL: missingAppURL
        )

        do {
            _ = try dispatcher.dispatchOneShot(
                request: PermissionHostRequest(
                    requirement: .requiresPermissionHost(.oneShot),
                    directFlag: false,
                    context: context,
                    arguments: ["doctor"]
                )
            ) {
                Issue.record("Should not run in-process when Permission Host is required and --direct is false")
                return PermissionHostOneShotResult(exitCode: 0, stdout: Data(), stderr: Data())
            }
            Issue.record("Expected missing Permission Host error")
        } catch let error as GrannyError {
            #expect(error.exitCode == .permissionOrGuardBlocked)
            #expect(error.remediation?.contains("install") == true)
        }
    }

    @Test("Live one-shot trampoline preserves stdout JSON, separates stderr, and propagates exit code")
    func liveOneShotTrampolinePreservesStreamsAndExitCode() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-host-oneshot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let appBundleURL = try MockPermissionHostBundles.makeOneShotAppBundle(in: tempRoot)
        let launcher = LivePermissionHostLauncher { bundleURL, args in
            let proc = Process()
            proc.executableURL = bundleURL.appendingPathComponent("Contents/MacOS/granny", isDirectory: false)
            proc.arguments = args
            try proc.run()
            return proc
        }

        let result = try launcher.runOneShot(
            appBundleURL: appBundleURL,
            arguments: ["mock-oneshot", "--exit", "3"]
        )

        #expect(result.exitCode == 3)
        #expect(String(data: result.stdout, encoding: .utf8) == "{\"error\":{\"code\":\"not_found\"}}\n")
        #expect(String(data: result.stderr, encoding: .utf8) == "diagnostic-line\n")
    }

    @Test("Live streaming trampoline flushes NDJSON lines immediately and terminates child cleanly")
    func liveStreamingTrampolineFlushesLinesAndTerminatesChildCleanly() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-host-stream-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let pidRecordURL = tempRoot.appendingPathComponent("child.pid")
        let appBundleURL = try MockPermissionHostBundles.makeStreamingAppBundle(
            in: tempRoot,
            pidFile: pidRecordURL
        )

        let launcher = LivePermissionHostLauncher { bundleURL, args in
            let proc = Process()
            proc.executableURL = bundleURL.appendingPathComponent("Contents/MacOS/granny", isDirectory: false)
            proc.arguments = args
            try proc.run()
            return proc
        }

        let state = StreamingCaptureState()
        _ = try launcher.runStreaming(
            appBundleURL: appBundleURL,
            arguments: ["messages", "watch"],
            onLine: { line in state.append(line) },
            shouldTerminate: { state.count >= 2 }
        )

        #expect(state.lines.count >= 2)
        #expect(state.lines[0].contains("\"ready\""))
        #expect(state.lines[1].contains("\"message\""))

        if let pidText = try? String(contentsOf: pidRecordURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let childPID = pid_t(pidText) {
            var attempts = 0
            while kill(childPID, 0) == 0 && attempts < 30 {
                usleep(50_000)
                attempts += 1
            }
            #expect(kill(childPID, 0) != 0)
        } else {
            Issue.record("Expected streaming mock app bundle to record its PID")
        }
    }

    private final class StreamingCaptureState: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []

        var lines: [String] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return storage.count
        }

        func append(_ line: String) {
            lock.lock()
            storage.append(line)
            lock.unlock()
        }
    }
}

private enum MockPermissionHostBundles {
    static func makeOneShotAppBundle(in root: URL) throws -> URL {
        let appURL = root.appendingPathComponent("Granny.app", isDirectory: true)
        let macOSURL = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSURL, withIntermediateDirectories: true)

        let destBinaryURL = macOSURL.appendingPathComponent("granny")
        let mockScript = """
        #!/bin/zsh
        stdout_file=""
        stderr_file=""
        exit_file=""
        exit_code="0"
        while [[ $# -gt 0 ]]; do
          case "$1" in
            --_granny-trampoline-stdout) stdout_file="$2"; shift 2 ;;
            --_granny-trampoline-stderr) stderr_file="$2"; shift 2 ;;
            --_granny-trampoline-exit) exit_file="$2"; shift 2 ;;
            --exit) exit_code="$2"; shift 2 ;;
            *) shift ;;
          esac
        done
        if [[ -n "$stdout_file" ]]; then
          printf '{"error":{"code":"not_found"}}\\n' > "$stdout_file"
        fi
        if [[ -n "$stderr_file" ]]; then
          printf 'diagnostic-line\\n' > "$stderr_file"
        fi
        if [[ -n "$exit_file" ]]; then
          printf '%s\\n' "$exit_code" > "$exit_file"
        fi
        exit "$exit_code"
        """
        try Data(mockScript.utf8).write(to: destBinaryURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destBinaryURL.path)
        return appURL
    }

    static func makeStreamingAppBundle(in root: URL, pidFile: URL) throws -> URL {
        let appURL = root.appendingPathComponent("GrannyStream.app", isDirectory: true)
        let macOSURL = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSURL, withIntermediateDirectories: true)

        let destBinaryURL = macOSURL.appendingPathComponent("granny")
        let mockScript = """
        #!/bin/zsh
        stream_fifo=""
        pid_out=""
        while [[ $# -gt 0 ]]; do
          case "$1" in
            --_granny-trampoline-stream) stream_fifo="$2"; shift 2 ;;
            --_granny-trampoline-pid) pid_out="$2"; shift 2 ;;
            *) shift ;;
          esac
        done
        printf '%s\\n' "$$" > "\(pidFile.path)"
        if [[ -n "$pid_out" ]]; then
          printf '%s\\n' "$$" > "$pid_out"
        fi
        trap 'exit 0' TERM INT
        if [[ -n "$stream_fifo" ]]; then
          exec 3>"$stream_fifo"
          printf '{"event":"ready","highWaterRowId":1}\\n' >&3
          printf '{"event":"message","rowId":2}\\n' >&3
          while true; do sleep 0.1; done
        fi
        """
        try Data(mockScript.utf8).write(to: destBinaryURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destBinaryURL.path)
        return appURL
    }
}
