import Darwin
import Foundation
import SmithCore
import Testing

@Suite("SmithPathSafety and SmithPublishedFile Consolidation Acceptance")
struct SmithPublishedFileTests {
    private static let eighteenProtectedRelativeRoots = [
        ".config/cobble",
        ".local/state/cobble",
        ".local/opt/cobble",
        "Library/Mail",
        "Library/Messages",
        "Library/Containers",
        "Library/Group Containers",
        "Library/Calendars",
        "Library/Reminders",
        "Library/Keychains",
        "Library/Cookies",
        "Library/Preferences",
        "Library/Application Support/Cobblesmith",
        "Library/Application Support/AddressBook",
        "Library/Application Support/CallHistoryDB",
        "Library/Application Support/CallHistoryTransactions",
        "Library/Application Support/com.apple.TCC",
        "Pictures/Photos Library.photoslibrary"
    ]

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Blocks all 16 protected home-relative roots, /System, volume aliases, and symlink escapes")
    func blocksProtectedRootsAliasesAndSymlinks() throws {
        let fakeHome = try makeTempDir(prefix: "smith-path-home")
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        #expect(SmithPathSafety.protectedHomeRelativePaths.count == 18)
        let declared = Set(SmithPathSafety.protectedHomeRelativePaths.map { $0.joined(separator: "/") })
        #expect(declared == Set(Self.eighteenProtectedRelativeRoots))

        let extraRoot = fakeHome.appendingPathComponent("VoiceMemosVault", isDirectory: true)
        let groupContainers = fakeHome.appendingPathComponent("Library/Group Containers", isDirectory: true)
        try FileManager.default.createDirectory(at: extraRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: groupContainers, withIntermediateDirectories: true)
        let symlinkEscape = fakeHome.appendingPathComponent("innocent-export-link")
        try FileManager.default.createSymbolicLink(at: symlinkEscape, withDestinationURL: groupContainers)

        let ctx = SmithPathValidationContext(
            homeDirectories: [fakeHome],
            additionalProtectedRoots: [extraRoot],
            environment: ["HOME": fakeHome.path]
        )
        for rel in Self.eighteenProtectedRelativeRoots {
            let inside = fakeHome.appendingPathComponent(rel).appendingPathComponent("nested/out.txt")
            assertSmithErrorCode("protected_output_path") {
                _ = try SmithPathSafety.validateDestinationURL(inside, context: ctx)
            }
        }
        assertSmithErrorCode("protected_output_path") {
            _ = try SmithPathSafety.validateDestinationURL(URL(fileURLWithPath: "/System/Library/x"), context: ctx)
        }
        assertSmithErrorCode("protected_output_path") {
            let alias = "/System/Volumes/Data" + fakeHome.appendingPathComponent("Library/Mail/x.txt").path
            _ = try SmithPathSafety.validatedOutputFile(alias, requireAbsolute: true, context: ctx)
        }
        assertSmithErrorCode("protected_output_path") {
            let linkSub = symlinkEscape.appendingPathComponent("s").path
            _ = try SmithPathSafety.validatedOutputDirectory(linkSub, context: ctx)
        }
        assertSmithErrorCode("protected_output_path") {
            _ = try SmithPathSafety.validateDestinationURL(extraRoot.appendingPathComponent("clip.srt"), context: ctx)
        }
        assertSmithErrorCode("invalid_output_path") {
            _ = try SmithPathSafety.validatedOutputDirectory("   ", context: ctx)
        }
        assertSmithErrorCode("invalid_output_path") {
            _ = try SmithPathSafety.validatedOutputFile("   ", context: ctx)
        }
    }

    @Test("Preserves caller-specific error codes, canonical root aliases, and filename sanitization")
    func preservesCallerErrorCodesAndCanonicalHelpers() throws {
        let fakeHome = try makeTempDir(prefix: "smith-caller-codes")
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        #expect(SmithPathSafety.canonicalComponents(forPath: "/tmp/cobble-x").prefix(2) == ["private", "tmp"])
        #expect(
            SmithPathSafety.canonicalComponents(forPath: "/System/Volumes/Data/Library/Exports/out").first == "Library"
        )
        #expect(SmithPathSafety.sanitizeFilename("../a/b:c") == "_._a_b_c")

        let mailPolicy = SmithPathSafetyErrorPolicy(
            invalidPath: { SmithError(code: "unsafe_attachment_destination", message: $0, exitCode: .usageError) },
            protectedPath: { SmithError(code: "unsafe_attachment_destination", message: $0, exitCode: .usageError) }
        )
        let mailCtx = SmithPathValidationContext(
            homeDirectories: [fakeHome],
            environment: ["HOME": fakeHome.path],
            policy: mailPolicy
        )
        assertSmithErrorCode("unsafe_attachment_destination") {
            _ = try SmithPathSafety.validatedOutputFile(
                fakeHome.appendingPathComponent(".config/cobble/scopes.json").path,
                requireAbsolute: true,
                context: mailCtx
            )
        }

        let transcriptPolicy = SmithPathSafetyErrorPolicy(
            invalidPath: { SmithError(code: "overwrite_refused", message: $0, exitCode: .usageError) },
            protectedPath: { SmithError(code: "overwrite_refused", message: $0, exitCode: .usageError) }
        )
        let transcriptCtx = SmithPathValidationContext(
            homeDirectories: [fakeHome],
            environment: ["HOME": fakeHome.path],
            policy: transcriptPolicy
        )
        assertSmithErrorCode("overwrite_refused") {
            _ = try SmithPathSafety.validateDestinationURL(
                fakeHome.appendingPathComponent("Library/Keychains/login.keychain-db"),
                context: transcriptCtx
            )
        }

        let allowedDir = try SmithPathSafety.validatedOutputDirectory(
            fakeHome.appendingPathComponent("Exports/Batch1").path,
            context: SmithPathValidationContext(homeDirectories: [fakeHome], environment: ["HOME": fakeHome.path])
        )
        #expect(allowedDir.lastPathComponent == "Batch1")
    }

    @Test("openOutputDirectory creates nested directories via O_NOFOLLOW and refuses symlink segments")
    func openOutputDirectoryEnforcesNoFollowTraversal() throws {
        let root = try makeTempDir(prefix: "smith-nofollow")
        defer { try? FileManager.default.removeItem(at: root) }
        let resolvedRoot = SmithPathSafety.resolvingExistingPrefix(root)

        let nested = resolvedRoot.appendingPathComponent("alpha/beta", isDirectory: true)
        let descriptor = try SmithPathSafety.openOutputDirectory(nested)
        defer { Darwin.close(descriptor) }
        #expect(descriptor >= 0)
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: nested.path, isDirectory: &isDir) && isDir.boolValue)

        let target = resolvedRoot.appendingPathComponent("real-target", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let symlinkSegment = resolvedRoot.appendingPathComponent("redirected")
        try FileManager.default.createSymbolicLink(at: symlinkSegment, withDestinationURL: target)

        assertSmithErrorCode("protected_output_path") {
            let badFD = try SmithPathSafety.openOutputDirectory(symlinkSegment.appendingPathComponent("child"))
            Darwin.close(badFD)
        }
    }

    @Test("SmithPublishedFile enforces overwrite refusal and restores overwritten files on mid-batch failure")
    func atomicPublishOverwriteAndRollback() throws {
        let root = try makeTempDir(prefix: "smith-publish")
        defer { try? FileManager.default.removeItem(at: root) }
        let outDir = SmithPathSafety.resolvingExistingPrefix(root.appendingPathComponent("out", isDirectory: true))
        let scratch = SmithPathSafety.resolvingExistingPrefix(root.appendingPathComponent("scratch", isDirectory: true))
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        let firstDest = outDir.appendingPathComponent("first.txt")
        let secondDest = outDir.appendingPathComponent("second.txt")
        try SmithPublishedFile.writeData(Data("initial-first".utf8), to: firstDest, overwrite: false)
        assertSmithErrorCode("destination_exists") {
            try SmithPublishedFile.writeData(Data("blocked".utf8), to: firstDest, overwrite: false)
        }
        #expect(try String(contentsOf: firstDest, encoding: .utf8) == "initial-first")

        try FileManager.default.createDirectory(at: secondDest, withIntermediateDirectories: true)
        let stage1Temp = scratch.appendingPathComponent("stage1.tmp")
        let stage2Temp = scratch.appendingPathComponent("stage2.tmp")
        try Data("updated-first".utf8).write(to: stage1Temp)
        try Data("updated-second".utf8).write(to: stage2Temp)

        let outFD = try SmithPathSafety.openOutputDirectory(outDir)
        defer { Darwin.close(outFD) }
        let failCtx = SmithPublishPinnedContext(directory: outDir, outputFD: outFD, scratch: scratch, overwrite: true)
        #expect(throws: SmithError.self) {
            try SmithPublishedFile.publishAll(
                [.init(temp: stage1Temp, destination: firstDest), .init(temp: stage2Temp, destination: secondDest)],
                context: failCtx
            )
        }
        #expect(try String(contentsOf: firstDest, encoding: .utf8) == "initial-first")
    }

    @Test("SmithPublishedFile.commit publishes multi-file batches atomically when overwrite is enabled")
    func commitMultiFileBatchAtomically() throws {
        let root = try makeTempDir(prefix: "smith-commit")
        defer { try? FileManager.default.removeItem(at: root) }
        let outDir = SmithPathSafety.resolvingExistingPrefix(root.appendingPathComponent("out", isDirectory: true))
        let scratch = SmithPathSafety.resolvingExistingPrefix(root.appendingPathComponent("scratch", isDirectory: true))
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        let firstDest = outDir.appendingPathComponent("first.txt")
        let secondDest = outDir.appendingPathComponent("second.txt")
        try SmithPublishedFile.writeData(Data("old-first".utf8), to: firstDest, overwrite: false)

        let clean1 = scratch.appendingPathComponent("clean1.tmp")
        let clean2 = scratch.appendingPathComponent("clean2.tmp")
        try Data("committed-first".utf8).write(to: clean1)
        try Data("committed-second".utf8).write(to: clean2)

        let warnings = try SmithPublishedFile.commit(
            [.init(temp: clean1, destination: firstDest), .init(temp: clean2, destination: secondDest)],
            overwrite: true,
            scratchDirectory: scratch
        )
        #expect(warnings.isEmpty)
        #expect(try String(contentsOf: firstDest, encoding: .utf8) == "committed-first")
        #expect(try String(contentsOf: secondDest, encoding: .utf8) == "committed-second")
    }

    @Test("Consolidation deletes duplicated domain helpers and scopes LadderKit attribution to SmithPathSafety")
    func consolidationDeletesDuplicatesAndScopesAttribution() throws {
        let deletedPaths = [
            "Sources/CobblePhotos/Export/PhotosPathSafety.swift",
            "Sources/CobblePhotos/Export/PhotosPublishedFile.swift",
            "Sources/SmithMLContract/TranscriptExportCommitter.swift"
        ]
        for relative in deletedPaths {
            let fullPath = repoRoot.appendingPathComponent(relative).path
            #expect(!FileManager.default.fileExists(atPath: fullPath), "Expected \(relative) to be removed")
        }

        let pathSafetySource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/SmithCore/SmithPathSafety.swift"),
            encoding: .utf8
        )
        let publishedFileSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/SmithCore/SmithPublishedFile.swift"),
            encoding: .utf8
        )
        #expect(pathSafetySource.contains("Apache-2.0"))
        #expect(pathSafetySource.contains("LadderKit"))
        #expect(!publishedFileSource.contains("LadderKit"))

        let notices = try String(
            contentsOf: repoRoot.appendingPathComponent("THIRD_PARTY_NOTICES.md"),
            encoding: .utf8
        )
        #expect(notices.contains("Sources/SmithCore/SmithPathSafety.swift"))
        #expect(!notices.contains("PhotosPathSafety.swift"))
        #expect(!notices.contains("SmithPublishedFile.swift"))
    }
}

extension SmithPublishedFileTests {
    @Test("Terminates on dot-dot segments after missing paths, re-resolves sibling symlinks, and accepts ./file")
    func handlesDotDotAfterMissingSegmentsAndRelativeDotSlashFiles() throws {
        let fakeHome = try makeTempDir(prefix: "smith-dotdot-home")
        defer { try? FileManager.default.removeItem(at: fakeHome) }
        let safeDir = fakeHome.appendingPathComponent("safe", isDirectory: true)
        let mailDir = fakeHome.appendingPathComponent("Library/Mail", isDirectory: true)
        try FileManager.default.createDirectory(at: safeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mailDir, withIntermediateDirectories: true)
        let siblingLink = fakeHome.appendingPathComponent("link-to-mail")
        try FileManager.default.createSymbolicLink(at: siblingLink, withDestinationURL: mailDir)

        let ctx = SmithPathValidationContext(homeDirectories: [fakeHome], environment: ["HOME": fakeHome.path])
        let collapsedSafe = URL(fileURLWithPath: safeDir.path + "/missing/../out.txt")
        let validatedSafe = try SmithPathSafety.validateDestinationURL(collapsedSafe, context: ctx)
        #expect(validatedSafe.lastPathComponent == "out.txt")

        let escapedViaMissingParent = URL(
            fileURLWithPath: safeDir.path + "/missing/../../link-to-mail/escaped.txt"
        )
        assertSmithErrorCode("protected_output_path") {
            _ = try SmithPathSafety.validateDestinationURL(escapedViaMissingParent, context: ctx)
        }

        let relativeDotSlash = try SmithPathSafety.validatedOutputFile("./architecture-preview.pdf", context: ctx)
        #expect(relativeDotSlash.lastPathComponent == "architecture-preview.pdf")
        assertSmithErrorCode("invalid_output_path") {
            _ = try SmithPathSafety.validatedOutputFile(
                "./architecture-preview.pdf",
                requireAbsolute: true,
                context: ctx
            )
        }

        assertSmithErrorCode("protected_output_path") {
            _ = try SmithPathSafety.validateDestinationURL(
                URL(fileURLWithPath: "/System/Volumes/Data/../probe"),
                context: ctx
            )
        }
        let dataBounceMail = "/System/Volumes/Data/../Data" + mailDir.appendingPathComponent("out.txt").path
        assertSmithErrorCode("protected_output_path") {
            _ = try SmithPathSafety.validateDestinationURL(URL(fileURLWithPath: dataBounceMail), context: ctx)
        }
        #expect(SmithPathSafety.canonicalComponents(forPath: "/Library/../tmp/out.txt").prefix(2) == ["private", "tmp"])
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func assertSmithErrorCode(_ expected: String, _ operation: () throws -> Void) {
        do {
            try operation()
            Issue.record("Expected SmithError(\(expected)), but call succeeded")
        } catch let error as SmithError {
            #expect(error.code == expected)
        } catch {
            Issue.record("Expected SmithError(\(expected)), got \(error)")
        }
    }
}
