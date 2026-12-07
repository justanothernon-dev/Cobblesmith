import Darwin
import Foundation
import SmithCore
import Testing

@Suite("ScopePolicy backward compatibility for unknown optional capabilities")
struct ScopePolicyCompatibilityTests {
    @Test("S-17: ScopeStore ignores unknown optional capability entries in scopes.json without failing closed")
    func ignoresUnknownOptionalCapabilitiesWithoutFailingClosed() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s17-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(
            at: tempDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rawToken = ScopeToken.generate()
        let scopesURL = tempDir.appendingPathComponent("scopes.json")
        try Self.writeForwardCompatibleScopes(to: scopesURL, digest: ScopeToken.sha256Hex(rawToken))

        let registry = DomainRegistry(descriptors: [
            DomainDescriptor(id: "mail", requiresScopedAccounts: true),
            DomainDescriptor(id: "messages")
        ])
        let loaded = try ScopeStore(url: scopesURL).load()
        let mailRule = try ScopePolicyEvaluator.authorize(
            token: rawToken,
            document: loaded,
            request: ScopeAccessRequest(domainId: "mail", requiredLevel: "r", requestedAccount: "work"),
            registry: registry
        )
        #expect(mailRule == ScopeDomainRule(level: "r", accounts: ["work"]))

        #expect(throws: SmithError.self) {
            try ScopePolicyEvaluator.authorize(
                token: rawToken,
                document: loaded,
                request: ScopeAccessRequest(domainId: "messages", requiredLevel: "r"),
                registry: registry
            )
        }
    }

    private static func writeForwardCompatibleScopes(to url: URL, digest: String) throws {
        let forwardJSON = """
        {
          "$schema": "./schemas/scopes.schema.json",
          "version": 1,
          "futureRootFlag": { "semanticIndexV2": true },
          "scopes": {
            "mail-reader": {
              "tokenSha256": "\(digest)",
              "createdAt": "2026-12-07T12:00:00Z",
              "optionalCapabilities": ["semantic_search", "audio_preview"],
              "domains": {
                "mail": { "level": "r", "accounts": ["work"], "futureOptionalHint": "headers-and-bodies" },
                "futureOptionalCapability": { "enabled": true, "tier": 2 },
                "disabledOptionalCapability": null
              }
            }
          }
        }
        """
        try Data(forwardJSON.utf8).write(to: url)
        _ = chmod(url.path, 0o600)
    }
}
