import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Packaging, Notices, and Transcribe Skill Acceptance")
struct PackagingAndSkillAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Combined transcribe Shipped Skill lives only in skills/ and covers transcribe and memos")
    func transcribeShippedSkillExistsWithoutDuplicateLoading() throws {
        let skillURL = repoRoot.appendingPathComponent("skills/transcribe/SKILL.md")
        #expect(FileManager.default.fileExists(atPath: skillURL.path))

        let duplicateAgents = repoRoot.appendingPathComponent(".agents/skills/transcribe")
        let duplicateClaude = repoRoot.appendingPathComponent(".claude/skills/transcribe")
        #expect(!FileManager.default.fileExists(atPath: duplicateAgents.path))
        #expect(!FileManager.default.fileExists(atPath: duplicateClaude.path))

        let content = try String(contentsOf: skillURL, encoding: .utf8)
        #expect(content.hasPrefix("---\n"))
        #expect(content.contains("name: transcribe"))
        #expect(content.contains("description:"))
        #expect(content.contains("cobble transcribe"))
        #expect(content.contains("cobble memos"))
        #expect(content.contains("--diarize"))
        #expect(content.contains("--memo"))
        #expect(content.contains("--offline"))
        #expect(content.contains("apple_tsrp"))
        #expect(content.contains("icloud_only"))

        let pluginURL = repoRoot.appendingPathComponent(".claude-plugin/plugin.json")
        let pluginObj = try JSONSerialization.jsonObject(with: Data(contentsOf: pluginURL)) as? [String: Any]
        #expect(pluginObj?["skills"] as? String == "./skills/")
    }

    @Test("THIRD_PARTY_NOTICES.md and README.md record FluidAudio, TSRP, transcribe, and memos accurately")
    func noticesAndReadmeRecordDependenciesAndCommands() throws {
        let noticesURL = repoRoot.appendingPathComponent("THIRD_PARTY_NOTICES.md")
        let notices = try String(contentsOf: noticesURL, encoding: .utf8)
        #expect(notices.contains("FluidAudio"))
        #expect(notices.contains("Apache"))
        #expect(notices.contains("TSRP"))
        #expect(notices.contains("MIT"))
        #expect(notices.contains("Diarizer"))

        let readmeURL = repoRoot.appendingPathComponent("README.md")
        let readme = try String(contentsOf: readmeURL, encoding: .utf8)
        #expect(readme.contains("cobble transcribe"))
        #expect(readme.contains("cobble memos"))
        #expect(readme.contains("transcribe"))

        let agentsURL = repoRoot.appendingPathComponent("AGENTS.md")
        let agents = try String(contentsOf: agentsURL, encoding: .utf8)
        #expect(agents.contains("skills/transcribe/"))
    }

    @Test("Installer bundles transcribe skill with zero LuxTtsG2pResources or Rust xcframework artifacts")
    func installerBundlesTranscribeSkillWithZeroCopyleftOrRustArtifacts() async throws {
        let tempHome = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-w4-install")
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let binaryURL = try await AudioFixtureBuilder.locateCobbleExecutable(repoRoot: repoRoot)
        let binDir = binaryURL.deletingLastPathComponent()

        let scriptURL = repoRoot.appendingPathComponent("scripts/install-macos.sh")
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = tempHome.path
        env["COBBLE_PREBUILT_BIN_DIR"] = binDir.path
        env["COBBLE_SKIP_LAUNCHSERVICES_SMOKE"] = "1"
        let localBin = tempHome.appendingPathComponent(".local/bin").path
        env["PATH"] = "\(localBin):/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

        let run = try await AudioFixtureBuilder.runProcess(
            executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: [scriptURL.path, "--sign-identity", "-"],
            environment: env
        )
        #expect(run.exitCode == 0, "Installer failed: \(run.stderr)")

        let appURL = tempHome.appendingPathComponent("Applications/Cobblesmith.app", isDirectory: true)
        let bundledSkill = appURL.appendingPathComponent("Contents/Resources/skills/transcribe/SKILL.md")
        #expect(FileManager.default.fileExists(atPath: bundledSkill.path))

        let agentsLink = tempHome.appendingPathComponent(".agents/skills/transcribe")
        let claudeLink = tempHome.appendingPathComponent(".claude/skills/transcribe")
        let agentsDest = try FileManager.default.destinationOfSymbolicLink(atPath: agentsLink.path)
        let claudeDest = try FileManager.default.destinationOfSymbolicLink(atPath: claudeLink.path)
        #expect(agentsDest.contains("Cobblesmith.app/Contents/Resources/skills/transcribe"))
        #expect(claudeDest.contains("Cobblesmith.app/Contents/Resources/skills/transcribe"))

        let enumerator = FileManager.default.enumerator(at: appURL, includingPropertiesForKeys: nil)
        var appPaths: [String] = []
        while let item = enumerator?.nextObject() as? URL {
            appPaths.append(item.path)
        }
        for forbidden in ["LuxTtsG2pResources", "NemoTextProcessing", ".xcframework", "cobble-ml"] {
            #expect(!appPaths.contains(where: { $0.contains(forbidden) }))
        }

        // cobble-ml installs beside the CLI copy, outside the app bundle, when the build directory holds one.
        let installedML = tempHome.appendingPathComponent(".local/opt/cobble/current/cobble-ml")
        let mlLauncher = tempHome.appendingPathComponent(".local/bin/cobble-ml")
        let builtML = FileManager.default.isExecutableFile(atPath: binDir.appendingPathComponent("cobble-ml").path)
        #expect(FileManager.default.isExecutableFile(atPath: installedML.path) == builtML)
        if builtML {
            let launcherDest = try FileManager.default.destinationOfSymbolicLink(atPath: mlLauncher.path)
            #expect(launcherDest == installedML.path)
        }
    }

    @Test("Installer --no-ml leaves cobble-ml out and refuses flags that need it")
    func installerNoMLSkipsRuntimeAndRejectsConflictingFlags() async throws {
        let tempHome = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-no-ml-install")
        defer { try? FileManager.default.removeItem(at: tempHome) }
        let binaryURL = try await AudioFixtureBuilder.locateCobbleExecutable(repoRoot: repoRoot)
        let scriptURL = repoRoot.appendingPathComponent("scripts/install-macos.sh")
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = tempHome.path
        env["COBBLE_PREBUILT_BIN_DIR"] = binaryURL.deletingLastPathComponent().path
        env["COBBLE_SKIP_LAUNCHSERVICES_SMOKE"] = "1"
        env["PATH"] = "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

        let conflict = try await AudioFixtureBuilder.runProcess(
            executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: [scriptURL.path, "--sign-identity", "-", "--no-ml", "--with-tts"],
            environment: env
        )
        #expect(conflict.exitCode != 0)
        #expect(conflict.stderr.contains("--no-ml"))
        #expect(!FileManager.default.fileExists(atPath: tempHome.appendingPathComponent("Applications").path))

        let run = try await AudioFixtureBuilder.runProcess(
            executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: [scriptURL.path, "--sign-identity", "-", "--no-ml", "--no-link-skills"],
            environment: env
        )
        #expect(run.exitCode == 0, "Installer failed: \(run.stderr)")
        let cliDir = tempHome.appendingPathComponent(".local/opt/cobble/current", isDirectory: true)
        #expect(FileManager.default.isExecutableFile(atPath: cliDir.appendingPathComponent("cobble").path))
        #expect(!FileManager.default.fileExists(atPath: cliDir.appendingPathComponent("cobble-ml").path))
        #expect(!FileManager.default.fileExists(atPath: tempHome.appendingPathComponent(".local/bin/cobble-ml").path))

        let help = try await AudioFixtureBuilder.runProcess(
            executable: URL(fileURLWithPath: "/bin/bash"), arguments: [scriptURL.path, "--help"], environment: env
        )
        for flag in ["--no-ml", "--with-tts", "--install-listener"] {
            #expect(help.stdout.contains(flag), "Installer help does not mention \(flag)")
        }
    }
}
