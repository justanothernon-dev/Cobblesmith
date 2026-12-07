import SmithTestSupport
import Testing

@Suite("Screen video and replay schemas")
struct ScreenSlice2SchemaTests {
    struct Example: Sendable {
        let command: [String]
        let response: String
    }

    static let fixtures = [
        Example(command: ["screen", "record"], response: #"""
        {"results":[{"appName":"Demo","bundleId":"org.example.demo","bytes":1627,
        "durationSeconds":3.04,"format":"mp4","path":"/tmp/example.mp4","windowId":17}]}
        """#),
        Example(command: ["screen", "buffer", "start"], response: #"""
        {"results":[{"appName":"Demo","bundleId":"org.example.demo","windowId":17,
        "expiresAt":"2026-12-07T12:05:00Z","maxClipSeconds":15,"startedAt":"2026-12-07T12:00:00Z",
        "sessionId":"6D9A1B2E-41C3-4F55-9D1A-2B3C4D5E6F70"}]}
        """#),
        Example(command: ["screen", "buffer", "status"], response: #"{"results":[]}"#),
        Example(
            command: ["screen", "buffer", "status"], response: #"{"results":[{"lastTerminationReason":"expired"}]}"#
        ),
        Example(command: ["screen", "buffer", "export"], response: #"""
        {"results":[{"appName":"Demo","bundleId":"org.example.demo","bytes":732,
        "durationSeconds":1.25,"format":"mp4","path":"/tmp/example.mp4","windowId":17,
        "sessionId":"6D9A1B2E-41C3-4F55-9D1A-2B3C4D5E6F70"}]}
        """#),
        Example(command: ["screen", "buffer", "stop"], response: #"{"results":[{"stopped":true,"wasRunning":false}]}"#)
    ]

    @Test("S-09 emitted video and replay schemas validate representative responses", arguments: fixtures)
    func schemaAcceptsFixture(_ fixture: Example) async throws {
        let errors = try await JSONSchemaChecker.violations(response: fixture.response, command: fixture.command)
        #expect(errors.isEmpty, "\(errors)")
    }
}
