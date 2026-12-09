import CobbleNotes
import Foundation
import SmithCore
import SmithTestSupport

/// Cleans up only folders whose create receipts were returned to this smoke run.
final class NotesSmokeCleanup {
    private let cli: URL
    private var folders: [NotesWriteReceipt] = []

    init(cli: URL) {
        self.cli = cli
    }

    private struct ReceiptPage: Decodable {
        let results: [NotesWriteReceipt]
    }

    func trackCreation(_ reply: TestProcessOutput) throws -> NotesWriteReceipt {
        let page = try JSONDecoder().decode(ReceiptPage.self, from: Data(reply.stdout.utf8))
        guard let folder = page.results.first else {
            throw SmithError(code: "smoke_failed", message: "Folder creation returned no receipt.")
        }
        return track(folder)
    }

    @discardableResult
    func track(_ folder: NotesWriteReceipt) -> NotesWriteReceipt {
        folders.append(folder)
        return folder
    }

    func run(_ exercise: () async throws -> Void) async throws {
        let result: Result<Void, Error>
        do {
            try await exercise()
            result = .success(())
        } catch {
            result = .failure(error)
        }
        var failures: [String] = []
        for folder in folders.reversed() {
            do {
                let reply = try await TestProcess.run(
                    executable: cli, arguments: ["notes", "folder", "trash", folder.id, "--account", folder.account],
                    standardInput: .nullDevice
                )
                if reply.exitCode != 0 {
                    failures.append("\(folder.id): \(reply.stdout)\(reply.stderr)")
                } else {
                    let page = try JSONDecoder().decode(ReceiptPage.self, from: Data(reply.stdout.utf8))
                    if page.results.first?.trashed != true {
                        failures.append("\(folder.id): trash receipt did not report trashed=true")
                    }
                }
            } catch {
                failures.append("\(folder.id): \(error)")
            }
        }
        if !failures.isEmpty {
            if case let .failure(error) = result { failures.insert("Smoke exercise: \(error)", at: 0) }
            throw SmithError(code: "smoke_cleanup_failed", message: failures.joined(separator: "\n"))
        }
        try result.get()
    }
}
