import Darwin
import Foundation
@testable import SmithCore
@testable import CobbleAudioRuntime
@testable import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Transcript export committer rollback")
struct TranscriptRollbackTests {
    @Test("A failed restore keeps the published file and the surviving backup and reports the backup path")
    func failedRestoreKeepsPublishedFileAndBackup() throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-restore-fail")
        defer { try? FileManager.default.removeItem(at: dir) }

        let destination = dir.appendingPathComponent("output.json")
        try Data("PUBLISHED".utf8).write(to: destination)
        // A directory cannot be renamed over a regular file, so the single restore rename fails
        // while the backup itself survives.
        let backup = dir.appendingPathComponent(".cobble-backup-stuck.tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        try Data("PREVIOUS".utf8).write(to: backup.appendingPathComponent("child.txt"))

        let descriptor = try SmithPathSafety.openOutputDirectory(dir)
        defer { close(descriptor) }
        let target = SmithPublishedFile.Entry(url: destination, directory: descriptor)
        let published = try #require(target.info())
        let error = try #require(throws: SmithError.self) {
            try SmithPublishedFile.rollback([
                .init(destination: target, backup: .init(url: backup, directory: descriptor), identity: published)
            ], policy: TranscriptExporter.publication)
        }

        #expect(error.code == "export_failed")
        #expect(error.retrySafe == false)
        #expect(error.message.contains(backup.path))
        #expect(try String(contentsOf: destination, encoding: .utf8) == "PUBLISHED")
        #expect(FileManager.default.fileExists(atPath: backup.appendingPathComponent("child.txt").path))
    }

    @Test("A successful restore reports nothing and puts the previous file back")
    func successfulRestoreThrowsNothing() throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-restore-ok")
        defer { try? FileManager.default.removeItem(at: dir) }

        let destination = dir.appendingPathComponent("output.json")
        try Data("PUBLISHED".utf8).write(to: destination)
        let backup = dir.appendingPathComponent(".cobble-backup-ok.tmp")
        try Data("PREVIOUS".utf8).write(to: backup)

        let descriptor = try SmithPathSafety.openOutputDirectory(dir)
        defer { close(descriptor) }
        let target = SmithPublishedFile.Entry(url: destination, directory: descriptor)
        let published = try #require(target.info())
        try SmithPublishedFile.rollback([
            .init(destination: target, backup: .init(url: backup, directory: descriptor), identity: published)
        ], policy: TranscriptExporter.publication)

        #expect(try String(contentsOf: destination, encoding: .utf8) == "PREVIOUS")
        #expect(!FileManager.default.fileExists(atPath: backup.path))
    }
}
