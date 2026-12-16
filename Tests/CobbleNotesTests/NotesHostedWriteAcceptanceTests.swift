import CobbleNotes
import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Hosted Apple Notes writes")
struct NotesHostedWriteAcceptanceTests {
    @Test(
        "A disposable Note can be created, updated, moved and trashed through the Permission Host",
        .enabled(if: ProcessInfo.processInfo.environment["COBBLE_RUN_LIVE_NOTES_SMOKE"] == "1")
    )
    func hostedWriteRoundTrip() async throws {
        let cli = SmithPaths.homeDirectoryURL().appendingPathComponent(".local/bin/cobble")
        let accounts: [NotesAccountItem] = try await results(cli, ["accounts"])
        let account = try #require(accounts.first { $0.accountType == "local" || $0.accountName == "On My Mac" }
                                   ?? accounts.first)
        let cleanup = NotesSmokeCleanup(cli: cli)
        try await cleanup.run { try await exercise(cli, account: account.accountId, cleanup: cleanup) }
    }

    @Test("Notes CLI rejects retired write syntax", arguments: [
        ["create", "--title", "Unused", "--html-file=unused.html"],
        ["update", "unused-id", "--title", "Unused", "--html-body=<p>unused</p>"],
        ["create", "--title", "Unused", "--dry-run"],
        ["checklist", "unused-id", "--add", "Unused", "--state=check"],
        ["checklist", "unused-id", "--add", "Unused", "--item=Unused"],
        ["reap-smoke"],
        ["prepare-write"],
        ["search"],
        ["unpin"],
        ["attach"],
        ["attachments"],
        ["table"],
        ["link"],
        ["folder", "rename"],
        ["list", "--view=summary"],
        ["get", "unused-id", "--view=full"],
        ["append", "unused-id", "--body", "Unused", "--text=Unused"],
        ["move", "unused-id", "--folder", "Unused", "--if-revision=unused"],
        ["pin", "unused-id", "--pinned", "true", "--if-revision=unused"]
    ])
    func rejectsRetiredWriteSyntax(_ arguments: [String]) async throws {
        let cli = try await TestCLI.buildIfMissing()
        let reply = try await TestProcess.run(
            executable: cli, arguments: ["notes"] + arguments, standardInput: .nullDevice
        )
        #expect(reply.exitCode == SmithExitCode.usageError.rawValue)
        let retired = try #require(arguments.last?.split(separator: "=", maxSplits: 1).first)
        #expect((reply.stdout + reply.stderr).contains(retired))
    }

    // Proves the CLI refuses one Note Tag on both --add and --remove with exit 2 before any host handoff.
    @Test("tag refuses an overlapping --add and --remove before the Permission Host", arguments: [
        ["--add", "launch", "--remove", "launch"],
        ["--add", "#launch", "--remove", "LAUNCH"]
    ])
    func tagOverlapFailsValidation(_ flags: [String]) async throws {
        let cli = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("notes-tag-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let reply = try await TestCLI.runIsolated(cli, ["notes", "tag", "unused-id"] + flags, home: home.path)
        #expect(reply.exitCode == SmithExitCode.usageError.rawValue)
        #expect((reply.stdout + reply.stderr).contains("only one of --add or --remove"))
    }

    private func exercise(_ cli: URL, account: String, cleanup: NotesSmokeCleanup) async throws {
        let name = SmithSmokePrefix.requiredPrefix + UUID().uuidString
        let folder = cleanup.track(try await write(cli, ["folder", "create", "--account", account, "--name", name]))
        let dest = cleanup.track(try await write(
            cli, ["folder", "create", "--parent", folder.id, "--name", name + "-dest"]
        ))
        let renamed = try await write(cli, ["folder", "update", dest.id, "--name", name + "-renamed"])
        #expect(renamed.name == name + "-renamed")
        let created = try await write(cli, ["create", "--folder", folder.id, "--title", name, "--body", "First line"])
        #expect(created.folderId == folder.id)
        let revision = try #require(created.revision)
        let updated = try await write(cli, ["update", created.id, "--if-revision", revision, "--body", "Updated line"])
        #expect(updated.id == created.id && updated.revision != revision)
        let found: [NoteReadItem] = try await results(cli, ["get", created.id])
        let text = try #require(found.first?.markdown)
        #expect(text.components(separatedBy: name).count == 2)
        #expect(text.contains("Updated line"))
        let moved = try await write(cli, ["move", created.id, "--folder", dest.id])
        #expect(moved.folderId == dest.id)
        let trashed = try await write(cli, ["trash", created.id])
        #expect(trashed.id == created.id && trashed.trashed == true)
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
