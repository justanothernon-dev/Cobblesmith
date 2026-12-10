import Foundation
import SmithTestSupport
import Testing

@Suite("Contacts Simplification Pruning Acceptance Lock")
struct ContactsPruningAcceptanceLockTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("MCSM-11: CLI rejects removed --dry-run on contacts create, update, and delete with exit 2")
    func cliRejectsRemovedDryRunFlag() async throws {
        let bin = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("contacts-lock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let cases: [[String]] = [
            ["contacts", "create", "--given-name", "Ada", "--dry-run"],
            ["contacts", "update", "card-1", "--given-name", "Ada", "--dry-run"],
            ["contacts", "delete", "card-1", "--dry-run"]
        ]
        for args in cases {
            let result = try await TestCLI.runIsolated(bin, args, home: home.path)
            #expect(result.exitCode == 2, "Expected exit 2 for `cobble \(args.joined(separator: " "))`")
        }
    }

    @Test("MCSM-11/12/13: Single invalidation owner, compact summary, Encodable coding, labels, region, CNError")
    func contactsAndIdentityStructuralContracts() throws {
        let repo = try readText("Sources/CobbleContacts/ContactsRepository.swift")
        #expect(!repo.contains("fetchAllContacts"))
        #expect(!repo.contains("contactExists"))
        #expect(!repo.contains("func updateContact(_ card: ContactsFullCard)"))

        let service = try readText("Sources/CobbleContacts/ContactsService.swift")
        let serviceWrites = try readText("Sources/CobbleContacts/ContactsService+Writes.swift")
        #expect(!service.contains("as? LiveContactsRepository"))
        #expect(service.contains("invalidateAfterWrite") || serviceWrites.contains("invalidateAfterWrite"))
        #expect(!serviceWrites.contains("func displayName("))

        let liveRepo = try readText("Sources/CobbleContacts/LiveContactsRepository.swift")
        #expect(!liveRepo.contains("contactResolver.invalidate()"))
        #expect(liveRepo.contains("CNErrorUserInfoValidationErrorsKey"))
        #expect(liveRepo.contains("CNErrorUserInfoKeyPathsKey"))

        let models = try readText("Sources/CobbleContacts/ContactsModels.swift")
        #expect(models.contains("public let card: ContactsFullCard"))

        let coding = try readText("Sources/CobbleContacts/ContactsCardCoding.swift")
        #expect(!coding.contains("init(from decoder:"))

        let liveStore = try readText("Sources/SmithIdentity/LiveContactStore.swift")
        #expect(liveStore.contains("static var compactKeys"))
        #expect(liveStore.contains("builtInLabels"))
        #expect(liveStore.contains("\"iPhone\""))
        #expect(liveStore.contains("\"Apple Watch\""))
        #expect(liveStore.contains("\"iCloud\""))

        let resolver = try readText("Sources/SmithIdentity/ContactResolver.swift")
        #expect(resolver.contains("defaultRegionCode()"))

        let warmRouter = try readText("Sources/cobble/WarmHostRouter.swift")
        #expect(warmRouter.contains("ContactResolver.defaultRegionCode()"))
        #expect(warmRouter.contains("preferTargetedEmailLookups: false"))
    }

    private func readText(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }
}
