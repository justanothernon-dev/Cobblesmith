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
}
