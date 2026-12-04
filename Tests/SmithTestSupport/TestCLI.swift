import Foundation
import SmithCore

package enum TestCLI {
    package static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    package static func executable() throws -> URL {
        let candidates = [".build/debug/cobble", ".build/arm64-apple-macosx/debug/cobble"]
        for path in candidates {
            let url = repoRoot.appendingPathComponent(path)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        throw SmithError(code: "binary_not_found", message: "Built cobble executable not found.")
    }

    package static func buildIfMissing() async throws -> URL {
        if let url = try? executable() { return url }
        _ = try await TestProcess.run(executable: URL(fileURLWithPath: "/usr/bin/env"),
                                      arguments: ["swift", "build", "--product", "cobble"],
                                      workingDirectory: repoRoot, timeout: .seconds(600))
        return try executable()
    }

    package static func runIsolated(
        _ executable: URL, _ arguments: [String], home: String, environment: [String: String] = [:]
    ) async throws -> TestProcessOutput {
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home
        env.removeValue(forKey: "COBBLE_SCOPE_TOKEN")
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
