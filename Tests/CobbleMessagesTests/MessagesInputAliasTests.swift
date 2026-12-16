import Foundation
import SmithCore
@testable import CobbleMessages
import SmithTestSupport
import Testing

/// Words people reach for are accepted instead of failing with a usage error.
@Suite("Messages and Contacts input aliases")
struct MessagesInputAliasTests {
    @Test("Only the six canonical tapback keys are accepted; love and haha are not aliases", arguments: [
        ("heart", "heart"), ("HEART", "heart"), ("laugh", "laugh"), ("Question", "question")
    ])
    func canonicalTapbackKeys(input: String, expected: String) throws {
        #expect(try MessagesWriteService.reactionKey(input) == expected)
        for alias in ["love", "Love", "haha", "HAHA"] {
            #expect(throws: SmithError.self) { try MessagesWriteService.reactionKey(alias) }
        }
    }

    @Test("contacts list exposes --query and --limit after retiring find and search")
    func contactsListReplacesFindAndSearch() async throws {
        let result = try await TestCLI.run(TestCLI.executable(), ["contacts", "list", "--help"])
        #expect(result.exitCode == 0)
        #expect(result.stdout.contains("--query") && result.stdout.contains("--limit"))
    }

    @Test("thread accepts --turns and rejects the retired --limit alias before reaching the host")
    func threadTurnsReplacesLimitAlias() async throws {
        let home = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-limit-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let isolated = ["COBBLE_APP_BUNDLE": "/tmp/missing-limit-\(UUID().uuidString)/Cobblesmith.app"]
        let target = "iMessage;-;+15550100181"
        let both = try await TestCLI.runIsolated(
            TestCLI.executable(), ["messages", "thread", target, "--limit", "1"],
            home: home.path, environment: isolated
        )
        #expect(both.exitCode == SmithExitCode.usageError.rawValue)
        let alone = try await TestCLI.runIsolated(
            TestCLI.executable(), ["messages", "thread", target, "--turns", "1"], home: home.path, environment: isolated
        )
        // Parsing passed: the isolated run reaches host routing and stops there.
        #expect(alone.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        let aloneError = (try JSONSerialization.jsonObject(with: Data(alone.stdout.utf8)) as? [String: Any])?["error"]
            as? [String: Any]
        #expect(aloneError?["code"] as? String == "permission_host_missing")
        let help = try await TestCLI.run(TestCLI.executable(), ["messages", "thread", "--help"])
        #expect(help.stdout.contains("--turns") && !help.stdout.contains("--limit"))
    }
}
