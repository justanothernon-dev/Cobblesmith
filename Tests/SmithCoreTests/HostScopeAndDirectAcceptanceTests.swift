import CryptoKit
import Darwin
import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Permission Host Scope Tokens and Direct Refusal Acceptance")
struct HostScopeAndDirectAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("CLI cobble scope create, list, revoke, and non-TTY setup enforce 0600 SHA-256 storage")
    func cliScopeCreateListRevokeAndNonTTYSetup() async throws {
        let binary = try await locateCobbleBinary()
        let home = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-scope-cli-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let nonTTYSetup = try await runCLI(binary, ["scope", "setup"], home: home.path)
        #expect(nonTTYSetup.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect(nonTTYSetup.stdout.contains("interactive_tty_required"))

        let created = try await runCLI(
            binary,
            ["scope", "create", "agent-social", "--allow", "messages:rw,contacts:r"],
            home: home.path
        )
        #expect(created.exitCode == 0)
        let createObj = try JSONSerialization.jsonObject(with: Data(created.stdout.utf8)) as? [String: Any]
        let createItem = (createObj?["results"] as? [[String: Any]])?.first
        let rawToken = createItem?["token"] as? String ?? ""
        #expect(rawToken.hasPrefix("cbl_"))

        let scopesURL = home.appendingPathComponent(".config/cobble/scopes.json")
        var info = stat()
        #expect(lstat(scopesURL.path, &info) == 0)
        #expect((info.st_mode & 0o777) == 0o600)

        let diskText = try String(contentsOf: scopesURL, encoding: .utf8)
        #expect(!diskText.contains(rawToken))
        let expectedHash = SHA256.hash(data: Data(rawToken.utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(diskText.contains(expectedHash))

        let scopedMintAttempt = try await runCLI(
            binary,
            ["scope", "list"],
            home: home.path,
            extraEnv: ["COBBLE_SCOPE_TOKEN": rawToken]
        )
        #expect(scopedMintAttempt.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect(scopedMintAttempt.stdout.contains("scope_denied"))

        let listed = try await runCLI(binary, ["scope", "list"], home: home.path)
        #expect(listed.exitCode == 0 && listed.stdout.contains("agent-social") && !listed.stdout.contains(rawToken))

        let revoked = try await runCLI(binary, ["scope", "revoke", "agent-social"], home: home.path)
        #expect(revoked.exitCode == 0)
        let afterRevoke = try String(contentsOf: scopesURL, encoding: .utf8)
        #expect(!afterRevoke.contains("agent-social"))
    }

    @Test("PermissionHostServer enforces cached Scope Tokens, custom ladders, accounts, and 0600 permissions")
    func serverEnforcesScopeLaddersAccountsAndFilePermissions() async throws {
        let home = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-scope-srv-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let configDir = home.appendingPathComponent(".config/cobble", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let scopesURL = configDir.appendingPathComponent("scopes.json")
        let token = "cbl_test_secret_token_99"
        let tokenHash = SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
        let doc = ScopeFileDocument(scopes: [
            "mail-drafter": ScopeEntry(
                tokenSha256: tokenHash,
                createdAt: "2026-12-03T15:00:00Z",
                domains: [
                    "contacts": ScopeDomainRule(level: "r"),
                    "mail": ScopeDomainRule(level: "draft", accounts: ["work"])
                ]
            )
        ])
        try writeScopes(doc, to: scopesURL, mode: 0o600)

        let registry = DomainRegistry(descriptors: [
            DomainDescriptor(id: "contacts", capabilityLevels: ["r", "rw"]),
            DomainDescriptor(
                id: "mail",
                writeLane: "mail",
                capabilityLevels: ["r", "draft", "rw", "send"],
                allowDirect: false
            )
        ])
        let paths = PermissionHostPaths.default(environment: ["HOME": home.path])
        let server = makeScopedTestServer(paths: paths, scopesURL: scopesURL, registry: registry)
        try server.start()
        defer { Task { await server.stop() } }
        let client = PermissionHostClient(paths: paths, buildCommit: "scope-v2")

        try await assertScopeDecisions(client: client, token: token, scopesURL: scopesURL, cwd: home.path)
    }

    @Test("Descriptors with allowDirect false refuse --direct and ignore config direct true")
    func descriptorRefusesDirectAndIgnoresConfigDirectTrue() throws {
        let mail = DomainDescriptor(
            id: "mail",
            writeLane: "mail",
            capabilityLevels: ["r", "draft", "rw", "send"],
            allowDirect: false
        )
        #expect(try DirectExecutionPolicy.shouldRunDirect(
            descriptor: mail, explicitDirect: nil, configDirect: true
        ) == false)
        #expect(try DirectExecutionPolicy.shouldRunDirect(
            descriptor: mail, explicitDirect: false, configDirect: true
        ) == false)

        do {
            _ = try DirectExecutionPolicy.shouldRunDirect(
                descriptor: mail, explicitDirect: true, configDirect: false
            )
            Issue.record("Expected explicit --direct on allowDirect=false domain to fail")
        } catch let error as SmithError {
            #expect(error.code == "direct_not_allowed")
            #expect(error.exitCode == .permissionOrGuardBlocked)
        }
    }

    private func makeScopedTestServer(
        paths: PermissionHostPaths,
        scopesURL: URL,
        registry: DomainRegistry
    ) -> PermissionHostServer {
        PermissionHostServer(
            paths: paths,
            scopesURL: scopesURL,
            registry: registry,
            buildCommit: "scope-v2",
            scopeResolver: { req in
                let domain = req.arguments.first ?? "contacts"
                let level = req.arguments.dropFirst().first ?? "r"
                let account = req.arguments.dropFirst(2).first
                return ScopeAccessRequest(domainId: domain, requiredLevel: level, requestedAccount: account)
            },
            oneShotHandler: { req, _ in
                PermissionHostOneShotResult(exitCode: 0, stdout: Data((req.arguments.joined(separator: ":")).utf8))
            }
        )
    }

    private func assertScopeDecisions(
        client: PermissionHostClient,
        token: String,
        scopesURL: URL,
        cwd: String
    ) async throws {
        let ownerOK = try await client.sendOneShot(PermissionHostWireRequest(
            kind: .oneShot, lane: .concurrent, buildCommit: "scope-v2",
            callerCwd: cwd, callerInteractiveTTY: true, arguments: ["mail", "send", "personal"]
        ))
        #expect(ownerOK.exitCode == 0)

        let allowedDraft = try await client.sendOneShot(PermissionHostWireRequest(
            kind: .oneShot, lane: .serializedWrite(domain: "mail"), buildCommit: "scope-v2",
            callerCwd: cwd, callerInteractiveTTY: false, arguments: ["mail", "draft", "work"], scopeToken: token
        ))
        #expect(allowedDraft.exitCode == 0)

        for deniedArgs in [["mail", "send", "work"], ["mail", "draft", "personal"], ["mail", "r"], ["photos", "r"]] {
            do {
                _ = try await client.sendOneShot(PermissionHostWireRequest(
                    kind: .oneShot, lane: .concurrent, buildCommit: "scope-v2",
                    callerCwd: cwd, callerInteractiveTTY: false, arguments: deniedArgs, scopeToken: token
                ))
                Issue.record("Expected scope_denied for \(deniedArgs)")
            } catch let error as SmithError {
                #expect(error.code == "scope_denied")
            }
        }

        do {
            _ = try await client.sendOneShot(PermissionHostWireRequest(
                kind: .oneShot, lane: .concurrent, buildCommit: "scope-v2",
                callerCwd: cwd, callerInteractiveTTY: false, arguments: ["contacts", "r"], scopeToken: "cbl_unknown"
            ))
            Issue.record("Expected unknown token to fail with scope_denied")
        } catch let error as SmithError {
            #expect(error.code == "scope_denied")
        }

        _ = chmod(scopesURL.path, 0o644)
        defer { _ = chmod(scopesURL.path, 0o600) }
        do {
            _ = try await client.sendOneShot(PermissionHostWireRequest(
                kind: .oneShot, lane: .concurrent, buildCommit: "scope-v2",
                callerCwd: cwd, callerInteractiveTTY: false, arguments: ["contacts", "r"], scopeToken: token
            ))
            Issue.record("Expected loose 0644 scopes.json permissions to fail closed with invalid_scopes")
        } catch let error as SmithError {
            #expect(error.code == "invalid_scopes")
        }
    }

    private func writeScopes(_ doc: ScopeFileDocument, to url: URL, mode: mode_t) throws {
        let data = try JSONEncoder().encode(doc)
        try data.write(to: url, options: .atomic)
        _ = chmod(url.path, mode)
    }

    private func locateCobbleBinary() async throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/cobble"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/cobble")
        ]
        for url in candidates where FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        _ = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--product", "cobble"],
            workingDirectory: repoRoot
        )
        for url in candidates where FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        throw SmithError(code: "binary_not_found", message: "Built cobble binary not found.")
    }

    private func runCLI(
        _ executable: URL,
        _ arguments: [String],
        home: String,
        extraEnv: [String: String] = [:]
    ) async throws -> TestProcessOutput {
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home
        env.removeValue(forKey: "COBBLE_SCOPE_TOKEN")
        for (key, value) in extraEnv { env[key] = value }
        return try await TestProcess.run(
            executable: executable,
            arguments: arguments,
            environment: env,
            standardInput: .nullDevice
        )
    }
}
