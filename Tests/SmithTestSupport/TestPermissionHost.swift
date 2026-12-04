import Foundation
import SmithCore

/// Owns one test host from launch through socket readiness and teardown.
package final class TestPermissionHost: Sendable {
    private let executable: URL
    private let environment: [String: String]
    private let process: Process

    package var isRunning: Bool { process.isRunning }
    package var terminationStatus: Int32 { process.terminationStatus }
    package var processIdentifier: Int32 { process.processIdentifier }

    private init(executable: URL, environment: [String: String]) throws {
        self.executable = executable
        self.environment = environment
        process = Process()
        process.executableURL = executable
        process.arguments = ["serve-host"]
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    package static func start(
        executable: URL, home: URL, environment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> TestPermissionHost {
        var env = environment
        env["HOME"] = home.path
        let client = PermissionHostClient(paths: .default(environment: env))
        let host = try TestPermissionHost(executable: executable, environment: env)
        let deadline = ContinuousClock.now + .seconds(5)
        while host.isRunning && ContinuousClock.now < deadline {
            if (try? client.isListening()) == true { return host }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw SmithError(code: "host_start_timeout", message: "Permission Host did not become ready.")
    }

    package func run(_ arguments: [String], scopeToken: String? = nil) async throws -> TestProcessOutput {
        var env = environment
        env["COBBLE_SCOPE_TOKEN"] = scopeToken
        return try await TestProcess.run(executable: executable, arguments: arguments, environment: env,
                                         standardInput: .nullDevice)
    }

    package func stop() { TestProcess.stop(process) }
    deinit { TestProcess.stop(process) }
}
