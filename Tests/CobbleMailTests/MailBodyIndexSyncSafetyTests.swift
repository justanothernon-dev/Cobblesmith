@testable import CobbleMail
import Darwin
import Foundation
import SmithCore
import Testing

@Suite("Mail Body Index sync safety")
struct MailBodyIndexSyncSafetyTests {
    private static let key: MailBodyIndexKey.Provider = { _ in
        MailBodyIndexKey(hex: "00112233445566778899aabbccddeeff")
    }

    private func withFilledIndex(_ body: (MailBodyIndex, URL) throws -> Void) throws {
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-idx-safety-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let url = root.appendingPathComponent("mail/body-index.sqlite")
        defer {
            chmod(url.path, 0o600)
            try? FileManager.default.removeItem(at: root)
        }
        let index = MailBodyIndex(url: url, key: Self.key)
        try index.update(storeVersion: "V10") { writer in
            try writer.write(MailBodyIndexBatch(
                documents: [writer.tokens.document(rowID: 5, accountID: "acct", text: "orbital telemetry")],
                watermarks: ["acct": 6]
            ))
        }
        try body(index, url)
    }

    @Test("A sync that cannot inspect the index metadata fails without removing the index")
    func unreadableMetadataIsNotTreatedAsMismatch() throws {
        try withFilledIndex { index, url in
            #expect(chmod(url.path, 0o000) == 0)
            let error = try #require(throws: SmithError.self) {
                try index.update(storeVersion: "V10") { _ in }
            }
            #expect(error.code == "mail_body_index_unavailable")
            #expect(FileManager.default.fileExists(atPath: url.path))

            #expect(chmod(url.path, 0o600) == 0)
            #expect(index.status().watermarkRowId == 6)
            #expect(try index.candidates([.word("orbital")], storeVersion: "V10", accountIDs: ["acct"]) == [5])
        }
    }

    @Test("An explicit owner rebuild replaces an index whose metadata cannot be inspected")
    func ownerRebuildReplacesUnreadableIndex() throws {
        try withFilledIndex { index, url in
            #expect(chmod(url.path, 0o000) == 0)
            try index.update(storeVersion: "V10", resetAll: true) { _ in }
            #expect(index.status() == MailBodyIndexStatus(present: true, storeVersion: "V10", watermarkRowId: 0,
                                                         pendingCount: 0))
        }
    }

    @Test("A confirmed store change still rebuilds the index")
    func confirmedMismatchRebuilds() throws {
        try withFilledIndex { index, _ in
            try index.update(storeVersion: "V11") { _ in }
            #expect(index.status() == MailBodyIndexStatus(present: true, storeVersion: "V11", watermarkRowId: 0,
                                                         pendingCount: 0))
        }
    }

    @Test("Orphaned sidecars beside an absent index are removed before a fresh index is created")
    func orphanedSidecarsAreRemovedBeforeCreate() throws {
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-idx-orphan-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let url = root.appendingPathComponent("mail/body-index.sqlite")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var staleInodes: [String: ino_t] = [:]
        for suffix in ["-wal", "-shm", "-journal"] {
            let path = url.path + suffix
            try Data("stale sidecar".utf8).write(to: URL(fileURLWithPath: path))
            // A second link keeps the stale inode alive so a fresh file can never reuse its number.
            #expect(link(path, root.appendingPathComponent("keep\(suffix)").path) == 0)
            var info = stat()
            #expect(lstat(path, &info) == 0)
            staleInodes[suffix] = info.st_ino
        }

        let index = MailBodyIndex(url: url, key: Self.key)
        try index.update(storeVersion: "V10") { _ in
            for (suffix, inode) in staleInodes {
                var info = stat()
                if lstat(url.path + suffix, &info) == 0 { #expect(info.st_ino != inode, "\(suffix) survived") }
            }
        }
        #expect(index.status() == MailBodyIndexStatus(present: true, storeVersion: "V10", watermarkRowId: 0,
                                                     pendingCount: 0))
    }
}
