import Darwin
import Foundation
import GrannyCore
import Testing

@Suite("PermissionHost Unit Tests")
struct PermissionHostUnitTests {
    @Test("Context detects the Permission Host from bundle, executable path, or environment")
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

private enum Fixture {
    static func makeTempRoot(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-unit-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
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
