import Darwin
import Foundation
import SmithSQLite
import Testing

@Suite("SmithSQLiteWritableDatabase")
struct SmithSQLiteWritableDatabaseTests {
    @Test("Creates an owner-only backup-excluded file, binds every value kind, and rolls back a failed transaction")
    func createsOwnerOnlyFileBindsEveryKindAndRollsBack() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-rw-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("nested/index.sqlite")
        let database = try SmithSQLiteWritableDatabase(path: url.path)

        var info = stat()
        #expect(stat(url.path, &info) == 0)
        #expect((info.st_mode & 0o777) == 0o600)
        #expect(stat(url.deletingLastPathComponent().path, &info) == 0)
        #expect((info.st_mode & 0o777) == 0o700)
        #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try database.integers("PRAGMA foreign_keys") == [1])

        try database.execute(
            "CREATE TABLE sample (id INTEGER PRIMARY KEY, real REAL, text TEXT, blob BLOB, empty BLOB)"
        )
        let bytes = Data([0, 1, 2, 255])
        try database.run(
            "INSERT INTO sample (id, real, text, blob, empty) VALUES (?, ?, ?, ?, ?)",
            [.integer(7), .real(0.25), .text("sample"), .blob(bytes), .blob(Data())]
        )
        try database.run("INSERT INTO sample (id, real) VALUES (?, ?)", [.integer(8), .null])
        let rows = try database.query("SELECT * FROM sample ORDER BY id") { $0 }
        #expect(rows.count == 2)
        #expect(rows[0].double("real") == 0.25)
        #expect(rows[0].string("text") == "sample")
        #expect(rows[0].data("blob") == bytes)
        #expect(rows[0].data("empty") == Data())
        #expect(rows[1].value("real") == .null)

        struct Stop: Error {}
        #expect(throws: Stop.self) {
            try database.transaction {
                try database.run("DELETE FROM sample")
                throw Stop()
            }
        }
        #expect(try database.integers("SELECT COUNT(*) FROM sample") == [2])
    }

    @Test("Refuses a symlink in place of the database file")
    func refusesSymlinkedFile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-rw-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("elsewhere.sqlite")
        let link = dir.appendingPathComponent("index.sqlite")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: SmithSQLiteError.self) { _ = try SmithSQLiteWritableDatabase(path: link.path) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }
}
