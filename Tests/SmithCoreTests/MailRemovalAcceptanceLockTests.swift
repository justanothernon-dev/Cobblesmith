import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Mail Removal Acceptance Lock")
struct MailRemovalAcceptanceLockTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("MCSM-01: CobbleMail files, targets, and registrations are removed while Library/Mail stays protected")
    func mailTargetFilesAndRegistrationsRemovedWhileProtectedPathRemains() throws {
        let fileManager = FileManager.default
        let removedPaths = [
            "Sources/CobbleMail",
            "Tests/CobbleMailTests",
            "Sources/cobble/MailCommand.swift",
            "skills/mail/SKILL.md"
        ]
        for relative in removedPaths {
            let url = repoRoot.appendingPathComponent(relative)
            #expect(!fileManager.fileExists(atPath: url.path), "Expected \(relative) to be deleted")
        }

        let packageSwift = try String(
            contentsOf: repoRoot.appendingPathComponent("Package.swift"),
            encoding: .utf8
        )
        #expect(!packageSwift.contains("CobbleMail"))
        #expect(!packageSwift.contains("CobbleMailTests"))

        let cobbleSwift = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/cobble/Cobble.swift"),
            encoding: .utf8
        )
        #expect(!cobbleSwift.contains("CobbleMail"))
        #expect(!cobbleSwift.contains("MailCLI"))

        let walStore = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/SmithSQLite/SmithSQLiteWALStore.swift"),
            encoding: .utf8
        )
        #expect(!walStore.contains("CobbleMail"))

        let declared = Set(SmithPathSafety.protectedHomeRelativePaths.map { $0.joined(separator: "/") })
        #expect(declared.contains("Library/Mail"))
    }

    @Test("MCSM-01/18: ADR 0011 standalone supersession, SVG cleanup, GLOSSARY, notices, and gitignore")
    func standaloneADRSVGsGlossaryNoticesAndGitignoreUpdated() throws {
        let adr0011 = try String(
            contentsOf: repoRoot.appendingPathComponent(
                "docs/adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md"
            ),
            encoding: .utf8
        )
        #expect(adr0011.contains("status: superseded"))
        #expect(!adr0011.contains("0019"))

        for svg in [
            "docs/assets/cobblesmith-architecture-light.svg",
            "docs/assets/cobblesmith-architecture-dark.svg"
        ] {
            let content = try String(contentsOf: repoRoot.appendingPathComponent(svg), encoding: .utf8)
            #expect(content.range(of: "mail", options: .caseInsensitive) == nil, "Found mail in \(svg)")
        }

        let gitignore = try String(
            contentsOf: repoRoot.appendingPathComponent(".gitignore"),
            encoding: .utf8
        )
        #expect(gitignore.contains(".scratch/"))

        let glossary = try String(
            contentsOf: repoRoot.appendingPathComponent("GLOSSARY.md"),
            encoding: .utf8
        )
        #expect(!glossary.contains("## Mail"))

        let notices = try String(
            contentsOf: repoRoot.appendingPathComponent("THIRD_PARTY_NOTICES.md"),
            encoding: .utf8
        )
        #expect(!notices.contains("mattt/Envelope"))
        #expect(!notices.contains("eneko-codes/apple-mail-mcp"))
        #expect(notices.contains("CobbleSemanticIndex"))
        #expect(notices.contains("mp-consulting/apple-mail-mcp"))

        let mapsSlice2 = try String(
            contentsOf: repoRoot.appendingPathComponent("Tests/CobbleMLBoundaryTests/MapsSlice2AcceptanceTests.swift"),
            encoding: .utf8
        )
        #expect(!mapsSlice2.contains("Sources/CobbleMail"))

        let mapsDocs = try String(
            contentsOf: repoRoot.appendingPathComponent(
                "Tests/CobbleMapsTests/MapsShippedSkillAndDocsAcceptanceTests.swift"
            ),
            encoding: .utf8
        )
        #expect(!mapsDocs.contains("`mail`,"))
    }

    @Test("MCSM-02a: Installer removes owned retired mail symlinks in linked mode")
    func installerRemovesOwnedRetiredMailSymlinks() async throws {
        let binDir = try await locateBuiltBinDirectory()
        let fileManager = FileManager.default
        let ownedHome = try makeTempDir(prefix: "cobble-mail-owned")
        defer { try? fileManager.removeItem(at: ownedHome) }

        let ownedAgents = ownedHome.appendingPathComponent(".agents/skills/mail")
        let ownedClaude = ownedHome.appendingPathComponent(".claude/skills/mail")
        try fileManager.createDirectory(at: ownedAgents.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: ownedClaude.deletingLastPathComponent(), withIntermediateDirectories: true)
        let appSkillTarget = ownedHome
            .appendingPathComponent("Applications/Cobblesmith.app/Contents/Resources/skills/mail")
        let repoSkillTarget = repoRoot.appendingPathComponent("skills/mail")
        try fileManager.createSymbolicLink(atPath: ownedAgents.path, withDestinationPath: appSkillTarget.path)
        try fileManager.createSymbolicLink(atPath: ownedClaude.path, withDestinationPath: repoSkillTarget.path)

        let ownedRun = try await runInstaller(
            home: ownedHome,
            prebuiltBinDir: binDir,
            arguments: ["--sign-identity", "-"]
        )
        #expect(ownedRun.exitCode == 0, "Installer stderr: \(ownedRun.stderr)")
        #expect((try? fileManager.attributesOfItem(atPath: ownedAgents.path)) == nil)
        #expect((try? fileManager.attributesOfItem(atPath: ownedClaude.path)) == nil)
    }

    @Test("MCSM-02a: Installer preserves foreign mail symlink, real mail directory, and --no-link-skills")
    func installerPreservesForeignAndRealMailPathsAndHonorsNoLinkSkills() async throws {
        let binDir = try await locateBuiltBinDirectory()
        let fileManager = FileManager.default

        let foreignHome = try makeTempDir(prefix: "cobble-mail-foreign")
        defer { try? fileManager.removeItem(at: foreignHome) }
        let foreignDir = foreignHome.appendingPathComponent("other-mail-skill", isDirectory: true)
        try fileManager.createDirectory(at: foreignDir, withIntermediateDirectories: true)
        let foreignAgents = foreignHome.appendingPathComponent(".agents/skills/mail")
        try fileManager.createDirectory(
            at: foreignAgents.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try fileManager.createSymbolicLink(atPath: foreignAgents.path, withDestinationPath: foreignDir.path)

        let realClaudeDir = foreignHome.appendingPathComponent(".claude/skills/mail", isDirectory: true)
        try fileManager.createDirectory(at: realClaudeDir, withIntermediateDirectories: true)
        let realMarker = realClaudeDir.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: realMarker)

        let foreignRun = try await runInstaller(
            home: foreignHome,
            prebuiltBinDir: binDir,
            arguments: ["--sign-identity", "-"]
        )
        #expect(foreignRun.exitCode == 0, "Installer stderr: \(foreignRun.stderr)")
        #expect((try? fileManager.destinationOfSymbolicLink(atPath: foreignAgents.path)) == foreignDir.path)
        #expect(fileManager.fileExists(atPath: realMarker.path))

        let noLinkHome = try makeTempDir(prefix: "cobble-mail-nolink")
        defer { try? fileManager.removeItem(at: noLinkHome) }
        let noLinkAgents = noLinkHome.appendingPathComponent(".agents/skills/mail")
        try fileManager.createDirectory(at: noLinkAgents.deletingLastPathComponent(), withIntermediateDirectories: true)
        let noLinkTarget = noLinkHome
            .appendingPathComponent("Applications/Cobblesmith.app/Contents/Resources/skills/mail")
        try fileManager.createSymbolicLink(atPath: noLinkAgents.path, withDestinationPath: noLinkTarget.path)

        let noLinkRun = try await runInstaller(
            home: noLinkHome,
            prebuiltBinDir: binDir,
            arguments: ["--no-link-skills", "--sign-identity", "-"]
        )
        #expect(noLinkRun.exitCode == 0, "Installer stderr: \(noLinkRun.stderr)")
        #expect((try? fileManager.destinationOfSymbolicLink(atPath: noLinkAgents.path)) == noLinkTarget.path)
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func locateBuiltBinDirectory() async throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug"),
            repoRoot.appendingPathComponent(".build/debug")
        ]
        for candidate in candidates {
            let bin = candidate.appendingPathComponent("cobble")
            let bundle = candidate.appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle")
            if FileManager.default.isExecutableFile(atPath: bin.path),
               FileManager.default.fileExists(atPath: bundle.path) {
                return candidate
            }
        }
        _ = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--product", "cobble"],
            workingDirectory: repoRoot
        )
        for candidate in candidates {
            let bin = candidate.appendingPathComponent("cobble")
            let bundle = candidate.appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle")
            if FileManager.default.isExecutableFile(atPath: bin.path),
               FileManager.default.fileExists(atPath: bundle.path) {
                return candidate
            }
        }
        throw SmithError(code: "missing_bin_dir", message: "Could not locate built cobble binary")
    }

    private func runInstaller(
        home: URL,
        prebuiltBinDir: URL,
        arguments: [String]
    ) async throws -> TestProcessOutput {
        let scriptURL = repoRoot.appendingPathComponent("scripts/install-macos.sh")
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        env["COBBLE_PREBUILT_BIN_DIR"] = prebuiltBinDir.path
        env["COBBLE_SKIP_LAUNCHSERVICES_SMOKE"] = "1"
        env["PATH"] = "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        return try await TestProcess.run(
            executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: [scriptURL.path] + arguments,
            environment: env
        )
    }
}
