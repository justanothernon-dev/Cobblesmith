import Foundation
import GrannyCore
import Testing

@Suite("Unified Warm Host Cutover, Installer, and Docs Acceptance")
struct UnifiedHostCutoverAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    @Test("Legacy trampoline and Messages-only socket host files and CLI subcommands are completely removed")
    func legacyHostFilesAndSubcommandsRemoved() throws {
        let deletedPaths = [
            "Sources/GrannyCore/PermissionHostTrampolineChild.swift",
            "Sources/GrannyCore/PermissionHostTransport.swift",
            "Sources/GrannyMessages/MessagesWriteHostServer.swift",
            "Sources/GrannyMessages/WriteHostSocketProtocol.swift"
        ]
        for relative in deletedPaths {
            let full = repoRoot.appendingPathComponent(relative).path
            #expect(!FileManager.default.fileExists(atPath: full), "Expected legacy file \(relative) to be deleted")
        }

        // Shared GrannySignalCleanup remains available in GrannyCore.
        let token = GrannySignalCleanup.register {}
        GrannySignalCleanup.unregister(token)

        let forbiddenTokens = [
            "PermissionHostTrampoline", "serve-write-host", "messages-write-host.sock", "granny messages stop-host"
        ]
        let sourcesURL = repoRoot.appendingPathComponent("Sources", isDirectory: true)
        let enumerator = FileManager.default.enumerator(at: sourcesURL, includingPropertiesForKeys: nil)
        while let fileURL = enumerator?.nextObject() as? URL {
            guard fileURL.pathExtension == "swift",
                  let text = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            for token in forbiddenTokens {
                #expect(!text.contains(token), "Legacy token \(token) survived in \(fileURL.lastPathComponent)")
            }
        }

        let binaryURL = try HostTestFixture.grannyExecutable()
        let rootHelp = try HostTestFixture.runCLI(executable: binaryURL, arguments: ["--help"], home: nil)
        #expect(rootHelp.exitCode == 0 && rootHelp.stdout.contains("stop-host"))
        #expect(!rootHelp.stdout.contains("serve-host"))

        let messagesHelp = try HostTestFixture.runCLI(
            executable: binaryURL, arguments: ["messages", "--help"], home: nil
        )
        #expect(messagesHelp.exitCode == 0)
        #expect(!messagesHelp.stdout.contains("stop-host"))
        #expect(!messagesHelp.stdout.contains("serve-write-host"))

        let removedSubcommand = try HostTestFixture.runCLI(
            executable: binaryURL, arguments: ["messages", "stop-host"], home: nil
        )
        #expect(removedSubcommand.exitCode == GrannyExitCode.usageError.rawValue)
    }

    @Test("Installer stops prior hosts cleanly and smoke-tests the unified Permission Host under isolated HOME")
    func installerSmokeTestsUnifiedHost() throws {
        let scriptURL = repoRoot.appendingPathComponent("scripts/install-macos.sh")
        let script = try String(contentsOf: scriptURL, encoding: .utf8)

        #expect(script.contains("permission-host.sock"))
        #expect(script.contains("stop-host"))
        #expect(script.contains("doctor"))
        #expect(!script.contains("serve-write-host"))
        #expect(!script.contains("messages-write-host.sock"))

        let syntax = Process()
        syntax.executableURL = URL(fileURLWithPath: "/bin/bash")
        syntax.arguments = ["-n", scriptURL.path]
        try syntax.run()
        syntax.waitUntilExit()
        #expect(syntax.terminationStatus == 0)
    }

    @Test("Glossary, ADR 0004, README, and Shipped Skills match unified warm Permission Host with zero private data")
    func docsGlossaryAdrAndSkillsSyncedAndPublicSafe() throws {
        let glossary = try read("GLOSSARY.md")
        let hostSection = glossary.components(separatedBy: "**Permission Host**:").dropFirst().first ?? ""
        let avoidLine = hostSection.components(separatedBy: "\n").first { $0.contains("_Avoid_:") } ?? ""
        #expect(avoidLine.contains("Write host"))

        let adr = try read("docs/adr/0004-on-demand-permission-host-and-cli-contract.md")
        #expect(adr.contains("permission-host.sock"))
        #expect(adr.contains("hostIdleTimeout"))
        #expect(adr.contains("secondaryIdleTimeout"))
        #expect(adr.contains("granny stop-host"))
        #expect(adr.contains("## Changelog"))

        let readme = try read("README.md")
        #expect(readme.contains("granny stop-host"))
        #expect(!readme.contains("granny messages stop-host"))
        #expect(readme.contains("hostIdleTimeout") || readme.contains("Permission Host"))

        let textingSkill = try read("skills/texting/SKILL.md")
        #expect(textingSkill.contains("granny stop-host"))
        #expect(!textingSkill.contains("granny messages stop-host"))
        #expect(!textingSkill.contains("### Write host"))
        #expect(textingSkill.contains("secondaryIdleTimeout"))

        let setupSkill = try read("skills/granny-setup/SKILL.md")
        #expect(setupSkill.contains("Permission Host"))
        #expect(setupSkill.contains("stop-host"))

        for relative in [
            "GLOSSARY.md",
            "docs/adr/0004-on-demand-permission-host-and-cli-contract.md",
            "README.md",
            "skills/texting/SKILL.md",
            "skills/granny-setup/SKILL.md"
        ] {
            let text = try read(relative)
            #expect(!text.contains("/Users/"), "Local home path found in \(relative)")
            #expect(!text.contains("TSS-"), "Private tracker ID found in \(relative)")
        }
    }

    private func read(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }
}
