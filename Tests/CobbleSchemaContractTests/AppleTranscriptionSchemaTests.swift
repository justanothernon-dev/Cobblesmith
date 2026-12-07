import Foundation
import SmithCore
import SmithTestSupport
import Testing

struct AppleTranscriptionSchemaTests {
    @Test(arguments: [["sample.wav"], ["--memo", "42"]])
    func appleDiarizationReturnsAStructuredUsageError(input: [String]) async throws {
        let binary = try await TestCLI.buildIfMissing()
        let result = try await TestProcess.run(
            executable: binary, arguments: ["transcribe", "--engine", "apple", "--diarize"] + input,
            standardInput: .nullDevice
        )
        #expect(result.exitCode == SmithExitCode.usageError.rawValue)
        #expect(result.stderr.isEmpty)
        #expect(result.stdout.split(separator: "\n").count == 1)
        let root = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        let error = try #require(root["error"] as? [String: Any])
        #expect(error["code"] as? String == "apple_diarization_unsupported")
        #expect((error["remediation"] as? String)?.contains("--engine fluid") == true)
        #expect(root["results"] == nil)
        #expect(try await JSONSchemaChecker.violations(response: result.stdout, command: ["error"]).isEmpty)
    }
}
