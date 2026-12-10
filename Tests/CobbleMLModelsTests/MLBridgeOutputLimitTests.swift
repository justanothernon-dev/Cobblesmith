import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("cobble reports cobble-ml output past the subprocess limit")
struct MLBridgeOutputLimitTests {
    @Test("S-15: cobble-ml writing more than 16 MiB fails as ml_output_limit_exceeded (exit 5, not retry-safe)")
    func oversizedOutputFailsTruthfully() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-ml-limit-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        let cobble = bin.appendingPathComponent("cobble")
        try files.copyItem(at: try await TestCLI.buildIfMissing(), to: cobble)
        let script = """
        #!/bin/bash
        set -euo pipefail
        if [[ "$1" == "status" ]]; then
            printf '{"cachedModels":[],"commit":"%s","traits":[],"version":"%s"}\\n' \\
                "\(SmithCore.buildCommit)" "\(SmithCore.version)"
            exit 0
        fi
        /bin/dd if=/dev/zero bs=1048576 count=17 2>/dev/null
        """
        let stub = bin.appendingPathComponent(MLRuntimePaths.executableName)
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment["PATH"] = "/usr/bin:/bin"
        let output = try await TestProcess.run(
            executable: cobble, arguments: ["classify", "--schema", "noul", "--text", "fixture"],
            environment: environment, workingDirectory: root, standardInput: .nullDevice
        )

        #expect(output.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
        let data = Data(output.stdout.utf8)
        let payload = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let error = try #require(payload["error"] as? [String: Any] ?? payload as [String: Any]?)
        #expect(error["code"] as? String == "ml_output_limit_exceeded")
        #expect(error["retrySafe"] as? Bool != true)
        #expect(!output.stdout.contains("ml_runtime_failed"))
    }
}
