import Darwin
import Foundation
import SmithTestSupport
import Testing

struct TestProcessDeadlineTests {
    @Test func deadlineTerminatesAStalledChild() async throws {
        await #expect(throws: POSIXError(.ETIMEDOUT)) {
            _ = try await TestProcess.run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["2"],
                                          timeout: .milliseconds(100))
        }
    }

    @Test func completedCommandReleasesItsBackgroundChild() async throws {
        let output = try await TestProcess.run(executable: URL(fileURLWithPath: "/bin/sh"),
                                               arguments: ["-c", "sleep 5 & echo $!"])
        let pid = try #require(Int32(output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { if kill(pid, 0) == 0 { kill(pid, SIGKILL) } }
        #expect(output.exitCode == 0)
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }
}
