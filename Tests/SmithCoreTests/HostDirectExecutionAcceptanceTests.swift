import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Permission Host Direct Execution Acceptance")
struct HostDirectExecutionAcceptanceTests {
    @Test("DomainDescriptor defaults allowDirect to false and refuses --direct fail-closed")
    func descriptorDefaultsToHostOnlyAndRefusesDirect() throws {
        let defaultDescriptor = DomainDescriptor(id: "host_only")
        #expect(defaultDescriptor.allowDirect == false)
        #expect(try DirectExecutionPolicy.shouldRunDirect(
            descriptor: defaultDescriptor, explicitDirect: nil, configDirect: true
        ) == false)
        #expect(try DirectExecutionPolicy.shouldRunDirect(
            descriptor: defaultDescriptor, explicitDirect: false, configDirect: true
        ) == false)

        do {
            _ = try DirectExecutionPolicy.shouldRunDirect(
                descriptor: defaultDescriptor, explicitDirect: true, configDirect: false
            )
            Issue.record("Expected explicit --direct on allowDirect=false domain to fail")
        } catch let error as SmithError {
            #expect(error.code == "direct_not_allowed")
            #expect(error.exitCode == .permissionOrGuardBlocked)
        }

        let directDescriptor = DomainDescriptor(id: "direct_ok", allowDirect: true)
        #expect(try DirectExecutionPolicy.shouldRunDirect(
            descriptor: directDescriptor, explicitDirect: true, configDirect: false
        ) == true)
        #expect(try DirectExecutionPolicy.shouldRunDirect(
            descriptor: directDescriptor, explicitDirect: nil, configDirect: true
        ) == true)
        #expect(try DirectExecutionPolicy.shouldRunDirect(
            descriptor: directDescriptor, explicitDirect: false, configDirect: true
        ) == false)
    }

    @Test("CLI rejects removed cobble scope subcommand and fails closed on --direct for host-only routes")
    func cliRejectsRemovedScopeAndHostOnlyDirect() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-direct-cli-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let removedScope = try await TestCLI.runIsolated(binary, ["scope", "list"], home: home.path)
        #expect(removedScope.exitCode == SmithExitCode.usageError.rawValue)
        #expect(removedScope.stdout.contains(#""code":"usage_error""#))

        let hostOnlyInvocations: [[String]] = [
            ["mail", "accounts", "--direct"],
            ["notes", "list", "--direct"],
            ["calls", "list", "--direct"],
            ["voicemail", "list", "--direct"],
            ["screen", "windows", "--direct"],
            ["transcribe", "--voicemail", "1", "--direct"]
        ]
        for args in hostOnlyInvocations {
            let output = try await TestCLI.runIsolated(binary, args, home: home.path)
            #expect(
                output.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue,
                "Expected exit 4 for \(args.joined(separator: " ")), got \(output.exitCode): \(output.stdout)"
            )
            #expect(
                output.stdout.contains(#""code":"direct_not_allowed""#),
                "Expected direct_not_allowed for \(args.joined(separator: " ")): \(output.stdout)"
            )
        }
    }

    @Test("PermissionHostServer executes concurrent and write-lane one-shot requests without scope gating")
    func serverExecutesRequestsDirectlyWithoutScopeTokens() async throws {
        let dir = try HostTestFixture.makeShortDir(prefix: "direct")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = HostTestFixture.paths(in: dir)
        let server = PermissionHostServer(paths: paths, buildCommit: "direct-v2") { req, _ in
            PermissionHostOneShotResult(exitCode: 0, stdout: Data(req.arguments.joined(separator: ":").utf8))
        }
        try server.start()
        defer { Task { await server.stop() } }
        let client = PermissionHostClient(paths: paths, buildCommit: "direct-v2")

        let readOK = try await client.sendOneShot(PermissionHostWireRequest(
            kind: .oneShot, lane: .concurrent, buildCommit: "direct-v2",
            callerCwd: dir.path, callerInteractiveTTY: false, arguments: ["mail", "accounts"]
        ))
        #expect(readOK.exitCode == 0)
        #expect(String(data: readOK.stdout, encoding: .utf8) == "mail:accounts")

        let writeOK = try await client.sendOneShot(PermissionHostWireRequest(
            kind: .oneShot, lane: .serializedWrite(domain: "notes"), buildCommit: "direct-v2",
            callerCwd: dir.path, callerInteractiveTTY: false, arguments: ["notes", "create"]
        ))
        #expect(writeOK.exitCode == 0)
        #expect(String(data: writeOK.stdout, encoding: .utf8) == "notes:create")
    }

    @Test("S-01: Messages CLI routes refuse --direct with exit 4 while SIP-on usage refusals still exit 2 pre-host")
    func messagesDomainRequiresHost() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-msg-direct-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let directInvocations: [[String]] = [
            ["messages", "recent", "--direct"],
            ["messages", "unread", "--direct"],
            ["messages", "watch", "--direct"],
            ["messages", "send", "+14155550101", "--text", "hi", "--direct"],
            ["messages", "index-scan", "--direct"]
        ]
        for args in directInvocations {
            let output = try await TestCLI.runIsolated(binary, args, home: home.path)
            #expect(
                output.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue,
                "Expected exit 4 for \(args.joined(separator: " ")), got \(output.exitCode): \(output.stdout)"
            )
            #expect(
                output.stdout.contains(#""code":"direct_not_allowed""#),
                "Expected direct_not_allowed for \(args.joined(separator: " ")): \(output.stdout)"
            )
        }

        let sipRefusal = try await TestCLI.runIsolated(
            binary, ["messages", "new", "+14155550101", "--title", "Group", "--text", "hi", "--direct"], home: home.path
        )
        #expect(
            sipRefusal.exitCode == SmithExitCode.usageError.rawValue,
            "Expected pre-host SIP usage_error exit 2, got \(sipRefusal.exitCode): \(sipRefusal.stdout)"
        )
    }
}
