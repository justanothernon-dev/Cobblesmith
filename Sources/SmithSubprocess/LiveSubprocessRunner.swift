import Foundation
import SmithCore

/// Live `swift-subprocess` adapter implementing deadline-bounded child process execution.
public struct LiveSubprocessRunner: SubprocessRunner {
    public init() {}

    public func run(_ invocation: SubprocessInvocation) async throws -> SubprocessResult {
        throw SubprocessFailure.launchFailed(executablePath: invocation.executablePath, message: "Unimplemented")
    }
}
