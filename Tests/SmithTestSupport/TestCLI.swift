import Foundation
import SmithCore

package enum TestCLI {
    package static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// SwiftPM places the test bundle (or standalone test executable) beside the products of this build.
    package static var productsDirectory: URL {
        Bundle(for: TestBundleMarker.self).bundleURL.deletingLastPathComponent()
    }

    package static func executable() throws -> URL {
        let url = productsDirectory.appendingPathComponent("cobble")
        guard FileManager.default.isExecutableFile(atPath: url.path) else {
            throw SmithError(code: "binary_not_found", message: "Missing cobble in the active test products directory.")
        }
        return url
    }

    /// The package's test graph builds cobble. A missing active product is a build error.
    package static func buildIfMissing() async throws -> URL {
        try executable()
    }

    package static func runIsolated(
        _ executable: URL, _ arguments: [String], home: String, environment: [String: String] = [:]
    ) async throws -> TestProcessOutput {
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home
        env.merge(environment) { _, override in override }
        return try await TestProcess.run(executable: executable, arguments: arguments, environment: env,
                                         standardInput: .nullDevice)
    }

    package static func run(
        _ executable: URL, _ arguments: [String], home: String? = nil, environment: [String: String] = [:]
    ) async throws -> TestProcessOutput {
        var env = ProcessInfo.processInfo.environment
        if let home { env["HOME"] = home }
        env.merge(environment) { _, override in override }
        return try await TestProcess.run(executable: executable, arguments: arguments, environment: env)
    }
}

private final class TestBundleMarker: NSObject {}
