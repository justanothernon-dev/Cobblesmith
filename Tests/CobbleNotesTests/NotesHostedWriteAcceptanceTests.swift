import CobbleNotes
import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Hosted Apple Notes writes")
struct NotesHostedWriteAcceptanceTests {
    @Test("A disposable Note can be created, updated, moved and trashed through the Permission Host")
    func hostedWriteRoundTrip() async throws {
        guard ProcessInfo.processInfo.environment["COBBLE_RUN_LIVE_NOTES_SMOKE"] == "1" else { return }
        let cli = SmithPaths.homeDirectoryURL().appendingPathComponent(".local/bin/cobble")
        let accounts: [NotesAccountItem] = try await results(cli, ["accounts"])
        let account = try #require(accounts.first { $0.accountType == "local" || $0.accountName == "On My Mac" }
                                   ?? accounts.first)
        let _: [String] = try await results(cli, ["reap-smoke"])
        do {
            try await exercise(cli, account: account.accountId)
        } catch {
            let _: [String] = try await results(cli, ["reap-smoke"])
            throw error
        }
        let _: [String] = try await results(cli, ["reap-smoke"])
        let remaining: [NotesFolderItem] = try await results(cli, ["folders", "--account", account.accountId])
        #expect(!remaining.contains { $0.name.hasPrefix(SmithSmokePrefix.requiredPrefix) })
    }

    private func exercise(_ cli: URL, account: String) async throws {
        let name = SmithSmokePrefix.requiredPrefix + UUID().uuidString
        try NotesSmokeReaper.validateSmokeName(name)
        let folder = try await write(cli, ["folder", "create", "--account", account, "--name", name])
        let dest = try await write(cli, ["folder", "create", "--parent", folder.id, "--name", name + "-dest"])
        let renamed = try await write(cli, ["folder", "rename", dest.id, "--name", name + "-renamed"])
        #expect(renamed.name == name + "-renamed")
        let created = try await write(cli, ["create", "--folder", folder.id, "--title", name, "--body", "First line"])
        #expect(created.folderId == folder.id)
        let revision = try #require(created.revision)
        let updated = try await write(cli, ["update", created.id, "--if-revision", revision, "--body", "Updated line"])
        #expect(updated.id == created.id && updated.revision != revision)
        let found: [NoteReadItem] = try await results(cli, ["get", created.id, "--view", "full"])
        let text = try #require(found.first?.plainText)
        #expect(text.components(separatedBy: name).count == 2)
        #expect(text.contains("Updated line"))
        let moved = try await write(cli, ["move", created.id, "--folder", dest.id])
        #expect(moved.folderId == dest.id)
        let trashed = try await write(cli, ["trash", created.id])
        #expect(trashed.id == created.id && trashed.trashed == true)
        let deletedFolder = try await write(cli, ["folder", "trash", dest.id])
        #expect(deletedFolder.trashed == true)
    }

    private func write(_ cli: URL, _ args: [String]) async throws -> NotesWriteReceipt {
        let rows: [NotesWriteReceipt] = try await results(cli, args)
        let receipt = try #require(rows.first)
        #expect(receipt.engine == "scriptingBridge")
        #expect(receipt.coreDataId?.hasPrefix("x-coredata://") == true)
        #expect((receipt.readbackAttempts ?? 0) > 0)
        return receipt
    }

    private struct Page<Item: Decodable>: Decodable {
        let results: [Item]
    }

    private func results<Item: Decodable>(_ cli: URL, _ args: [String]) async throws -> [Item] {
        let output = try await TestCLI.run(cli, ["notes"] + args)
        guard output.exitCode == 0 else {
            throw SmithError(code: "smoke_failed", message: "Hosted \(args[0]) returned \(output.exitCode). "
                             + output.stdout + output.stderr)
        }
        return try JSONDecoder().decode(Page<Item>.self, from: Data(output.stdout.utf8)).results
    }
}
