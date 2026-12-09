import Foundation
import SmithCore
import SmithSubprocess
import Testing

@Suite("Subprocess Output Limit and ADR 0018 Lock (S-15)")
struct SubprocessOutputLimitLockTests {
    @Test("S-15: LiveSubprocessRunner throws outputLimitExceeded when stdout or stderr exceeds 16 MiB")
    func liveSubprocessRunnerEnforces16MiBOutputCapOnStdoutAndStderr() async throws {
        let runner = LiveSubprocessRunner()
        let stdoutErr = await #expect(throws: SubprocessFailure.self) {
            _ = try await runner.run(SubprocessInvocation(
                executablePath: "/bin/sh",
                arguments: ["-c", "dd if=/dev/zero bs=1048576 count=17 2>/dev/null"],
                timeout: .seconds(10)
            ))
        }
        #expect(String(describing: stdoutErr).contains("outputLimitExceeded"))

        let stderrErr = await #expect(throws: SubprocessFailure.self) {
            _ = try await runner.run(SubprocessInvocation(
                executablePath: "/bin/sh",
                arguments: ["-c", "dd if=/dev/zero bs=1048576 count=17 >&2"],
                timeout: .seconds(10)
            ))
        }
        #expect(String(describing: stderrErr).contains("outputLimitExceeded"))
    }

    @Test("ADR 0018 records core pruning, schema/scope retirement, and reserved ADR 0016/0017 numbers")
    func adr0018ExistsAndRecordsReservedNumbers() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let adrURL = repoRoot.appendingPathComponent(
            "docs/adr/0018-core-pruning-schema-scope-retirement-and-hardened-host.md"
        )
        #expect(FileManager.default.fileExists(atPath: adrURL.path))
        let text = try String(contentsOf: adrURL, encoding: .utf8)
        #expect(text.contains("0016") && text.contains("0017"))
    }
}
