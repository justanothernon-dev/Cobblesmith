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
}
