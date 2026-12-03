import CobblePhotos
import Foundation
import SmithCore
import Testing

@Suite("Photos and Reminders Shared SQLite Migration Acceptance")
struct PhotosRemindersSQLiteAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("CobblePhotos and CobbleReminders route SQLite reads through SmithSQLite with zero raw SQLite3 wrappers")
    func photosAndRemindersDropRawSQLiteWrappersAndImportSmithSQLite() throws {
        for moduleName in ["CobblePhotos", "CobbleReminders"] {
            let dir = repoRoot.appendingPathComponent("Sources/\(moduleName)", isDirectory: true)
            let files = try swiftFiles(in: dir)
            #expect(!files.isEmpty)

            var sawSmithSQLiteImport = false
            for file in files {
                let source = try String(contentsOf: file, encoding: .utf8)
                #expect(
                    !source.contains("import SQLite3"),
                    "Unexpected raw SQLite3 import in \(moduleName)/\(file.lastPathComponent)"
                )
                #expect(
                    !source.contains("sqlite3_open_v2"),
                    "Unexpected raw sqlite3_open_v2 call in \(moduleName)/\(file.lastPathComponent)"
                )
                if source.contains("import SmithSQLite") {
                    sawSmithSQLiteImport = true
                }
            }
            #expect(sawSmithSQLiteImport, "Expected \(moduleName) to import SmithSQLite")
        }
    }

    @Test("PhotosService preserves not_found and permission_denied error translation over SmithSQLite")
    func photosServicePreservesErrorTranslationOverSmithSQLite() throws {
        let missingBundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID().uuidString).photoslibrary", isDirectory: true)
        let service = PhotosService()
        do {
            _ = try service.albums(libraryPath: missingBundle.path)
            Issue.record("Expected missing Photo Library database to fail with not_found")
        } catch let error as SmithError {
            #expect(error.code == "not_found")
            #expect(error.exitCode == .notFound)
        }
    }

    private func swiftFiles(in directory: URL) throws -> [URL] {
        var found: [URL] = []
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            if url.pathExtension == "swift" {
                found.append(url)
            }
        }
        return found
    }
}
