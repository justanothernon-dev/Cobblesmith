import Darwin
import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Phase 0 Adversarial Review Regression Tests")
struct Phase0ReviewFixesUnitTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Empty COBBLE_SCOPE_TOKEN fails closed and ScopeStore enforces exact 0600 O_NOFOLLOW")
    func emptyScopeTokenAndExactModeEnforced() throws {
        let presentEmpty = ScopeToken.fromEnvironment(["COBBLE_SCOPE_TOKEN": ""])
        #expect(presentEmpty == "")
        #expect(ScopeToken.fromEnvironment([:]) == nil)

        let dir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-rev-scope-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let scopesURL = dir.appendingPathComponent("scopes.json")
        let store = ScopeStore(url: scopesURL)
        try store.mutate { doc in
            doc.scopes["a"] = ScopeEntry(
                tokenSha256: String(repeating: "a", count: 64),
                createdAt: "2026-12-03T16:00:00Z",
                domains: ["contacts": ScopeDomainRule(level: "r")]
            )
        }
        #expect(try store.load().scopes["a"] != nil)

        // Exact 0600 is required; 0400 and 0700 must fail closed.
        for badMode: mode_t in [0o400, 0o700] {
            _ = chmod(scopesURL.path, badMode)
            #expect(throws: SmithError.self) { _ = try store.load() }
        }
        _ = chmod(scopesURL.path, 0o600)
        #expect(throws: SmithError.self) {
            try ScopePolicyEvaluator.authorize(
                token: "",
                document: try store.load(),
                request: ScopeAccessRequest(domainId: "contacts", requiredLevel: "r")
            )
        }
    }

    @Test("PermissionHostWireRequest.Lane keeps v1 string wire compatibility for concurrent and serializedWrite")
    func laneWireCompatibility() throws {
        let encodedConcurrent = try JSONEncoder().encode(PermissionHostWireRequest.Lane.concurrent)
        #expect(String(data: encodedConcurrent, encoding: .utf8) == "\"concurrent\"")
        let decodedV1Write = try JSONDecoder().decode(
            PermissionHostWireRequest.Lane.self,
            from: Data("\"serializedWrite\"".utf8)
        )
        #expect(decodedV1Write == .serializedWrite(domain: "messages"))
        let domainLane = PermissionHostWireRequest.Lane.serializedWrite(domain: "calendar")
        let roundTrip = try JSONDecoder().decode(
            PermissionHostWireRequest.Lane.self,
            from: JSONEncoder().encode(domainLane)
        )
        #expect(roundTrip == domainLane)
    }

    @Test("Schema catalog aligns with real subcommands, doctor signatureKind, watch timestamp, and --full errors")
    func schemaAlignmentAndFullErrorRendering() async throws {
        let binary = try await locateCobbleBinary()
        let home = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-rev-sch-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let listOut = try await runCLI(binary, ["schema", "--list"], home: home.path)
        #expect(listOut.exitCode == 0)
        #expect(listOut.stdout.contains("\"contacts.find\""))
        #expect(listOut.stdout.contains("\"calendar.calendars\""))
        #expect(listOut.stdout.contains("\"messages.who\""))
        #expect(!listOut.stdout.contains("\"contacts.search\""))
        #expect(!listOut.stdout.contains("\"contacts.list\""))
        #expect(!listOut.stdout.contains("\"photos.large\""))

        let doctorSchema = try await runCLI(binary, ["schema", "doctor"], home: home.path)
        #expect(doctorSchema.stdout.contains("\"signatureKind\""))
        #expect(!doctorSchema.stdout.contains("\"signing\""))

        let watchSchema = try await runCLI(binary, ["schema", "messages", "watch"], home: home.path)
        #expect(watchSchema.stdout.contains("\"timestamp\""))

        let fullErr = try await runCLI(binary, ["schema", "nonexistent", "--full"], home: home.path)
        #expect(fullErr.exitCode != 0 && fullErr.stdout.contains("\"retrySafe\":false"))
    }

    private func locateCobbleBinary() async throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/cobble"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/cobble")
        ]
        for url in candidates where FileManager.default.isExecutableFile(atPath: url.path) { return url }
        throw SmithError(code: "binary_not_found", message: "Built cobble binary not found.")
    }

    private func runCLI(_ executable: URL, _ arguments: [String], home: String) async throws -> TestProcessOutput {
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home
        env.removeValue(forKey: "COBBLE_SCOPE_TOKEN")
        return try await TestProcess.run(
            executable: executable, arguments: arguments, environment: env, standardInput: .nullDevice
        )
    }
}
