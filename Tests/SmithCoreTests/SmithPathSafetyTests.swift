import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("SmithPathSafety CallHistoryDB and Cross-Domain Exporter Protection")
struct SmithPathSafetyTests {
    @Test("S-13: SmithPathSafety blocks CallHistoryDB and CallHistoryTransactions directly, via aliases, and symlinks")
    func blocksCallHistoryProtectedRootsAndSymlinkEscapes() throws {
        let fakeHome = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-ps-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let declared = Set(SmithPathSafety.protectedHomeRelativePaths.map { $0.joined(separator: "/") })
        #expect(declared.contains("Library/Application Support/CallHistoryDB"))
        #expect(declared.contains("Library/Application Support/CallHistoryTransactions"))

        let callDBDir = fakeHome.appendingPathComponent(
            "Library/Application Support/CallHistoryDB",
            isDirectory: true
        )
        let callTxDir = fakeHome.appendingPathComponent(
            "Library/Application Support/CallHistoryTransactions",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: callDBDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: callTxDir, withIntermediateDirectories: true)

        let symlinkToCalls = fakeHome.appendingPathComponent("exports-escape")
        try FileManager.default.createSymbolicLink(at: symlinkToCalls, withDestinationURL: callDBDir)

        let ctx = SmithPathValidationContext(
            homeDirectories: [fakeHome],
            environment: ["HOME": fakeHome.path]
        )

        for target in [
            callDBDir.appendingPathComponent("CallHistory.storedata"),
            callDBDir.appendingPathComponent("nested/clip.amr"),
            callTxDir.appendingPathComponent("tx.log"),
            symlinkToCalls.appendingPathComponent("clip.amr")
        ] {
            expectProtectedPath {
                _ = try SmithPathSafety.validateDestinationURL(target, context: ctx)
            }
            expectProtectedPath {
                _ = try SmithPathSafety.validatedOutputFile(target.path, requireAbsolute: true, context: ctx)
            }
        }

        let volumeAlias = "/System/Volumes/Data" + callTxDir.appendingPathComponent("tx.log").path
        expectProtectedPath {
            _ = try SmithPathSafety.validatedOutputFile(volumeAlias, requireAbsolute: true, context: ctx)
        }
        expectProtectedPath {
            _ = try SmithPathSafety.validatedOutputDirectory(callDBDir.path, context: ctx)
        }
    }

    @Test("S-13: Existing domain exporter (cobble transcribe --out) refuses CallHistoryDB and CallHistoryTransactions")
    func existingDomainExporterRefusesCallHistoryRoots() async throws {
        let cobble = try await TestCLI.buildIfMissing()
        let fakeHome = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-ps-exp-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let wavURL = fakeHome.appendingPathComponent("sample.wav")
        try AudioFixtureBuilder.writeSineWAV(to: wavURL, durationSeconds: 0.25)

        for relative in [
            "Library/Application Support/CallHistoryDB/CallHistory.storedata.txt",
            "Library/Application Support/CallHistoryTransactions/tx.txt"
        ] {
            let blockedOut = fakeHome.appendingPathComponent(relative)
            let run = try await TestCLI.runIsolated(
                cobble,
                ["transcribe", "--engine", "apple", "--format", "txt", "--out", blockedOut.path, wavURL.path],
                home: fakeHome.path,
                environment: ["HOME": fakeHome.path]
            )
            #expect(run.exitCode != 0, "Expected protected refusal for \(relative), got exit 0: \(run.stdout)")
            #expect(run.stdout.contains(#""code":"overwrite_refused""#)
                || run.stdout.contains(#""code":"protected_output_path""#))
            #expect(!FileManager.default.fileExists(atPath: blockedOut.path))
        }
    }

    private func expectProtectedPath(_ operation: () throws -> Void) {
        do {
            try operation()
            Issue.record("Expected protected_output_path error, but validation succeeded")
        } catch let error as SmithError {
            #expect(error.code == "protected_output_path")
            #expect(error.exitCode == .permissionOrGuardBlocked)
        } catch {
            Issue.record("Expected SmithError(protected_output_path), got \(error)")
        }
    }
}
