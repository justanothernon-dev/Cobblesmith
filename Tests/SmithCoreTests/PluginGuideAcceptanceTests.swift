import Foundation
import SmithCore
import Testing

@Suite("Plugin Guide and Docs Acceptance")
struct PluginGuideAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Claude plugin and marketplace manifests are valid JSON and keep shipped skills outside .agents/skills")
    func pluginAndMarketplaceManifestsAreValidAndNonDuplicating() throws {
        let marketplaceURL = repoRoot.appendingPathComponent(".claude-plugin/marketplace.json")
        let pluginURL = repoRoot.appendingPathComponent(".claude-plugin/plugin.json")

        #expect(FileManager.default.fileExists(atPath: marketplaceURL.path))
        #expect(FileManager.default.fileExists(atPath: pluginURL.path))

        let marketplaceObj = try JSONSerialization.jsonObject(
            with: Data(contentsOf: marketplaceURL)
        ) as? [String: Any]
        let pluginObj = try JSONSerialization.jsonObject(
            with: Data(contentsOf: pluginURL)
        ) as? [String: Any]

        let pluginName = pluginObj?["name"] as? String
        let pluginVersion = pluginObj?["version"] as? String
        #expect(pluginName?.isEmpty == false)
        #expect(pluginVersion == SmithCore.version)
        #expect((pluginObj?["description"] as? String)?.isEmpty == false)

        let pluginsList = marketplaceObj?["plugins"] as? [[String: Any]]
        #expect(pluginsList?.isEmpty == false)
        #expect(pluginsList?.first?["name"] as? String == pluginName)
        #expect(pluginsList?.first?["source"] as? String == "./")

        for shipped in ["photos", "cobblesmith-setup"] {
            let shippedSkill = repoRoot.appendingPathComponent("skills/\(shipped)/SKILL.md")
            #expect(FileManager.default.fileExists(atPath: shippedSkill.path))

            let duplicateAgents = repoRoot.appendingPathComponent(".agents/skills/\(shipped)")
            let duplicateClaude = repoRoot.appendingPathComponent(".claude/skills/\(shipped)")
            #expect(!FileManager.default.fileExists(atPath: duplicateAgents.path))
            #expect(!FileManager.default.fileExists(atPath: duplicateClaude.path))
        }
    }

    @Test("cobblesmith-setup skill has valid frontmatter and guides --no-link-skills, authorize, and doctor drift")
    func cobblesmithSetupSkillCoversPluginGuidedWorkflow() throws {
        let skillURL = repoRoot.appendingPathComponent("skills/cobblesmith-setup/SKILL.md")
        let content = try String(contentsOf: skillURL, encoding: .utf8)

        #expect(content.hasPrefix("---\n"))
        #expect(content.contains("name: cobblesmith-setup"))
        #expect(content.contains("description:"))
        #expect(content.contains("scripts/install-macos.sh --no-link-skills"))
        #expect(content.contains("cobble authorize"))
        #expect(content.contains("cobble doctor"))
        #expect(content.lowercased().contains("commit"))
    }

    @Test("ADR 0006 changelog and README document standalone and plugin-guided install routes plus CLT prerequisites")
    func adr0006AndReadmeDocumentBothRoutesAndCLTBehavior() throws {
        let adrURL = repoRoot.appendingPathComponent("docs/adr/0006-install-and-skill-delivery.md")
        let adrContent = try String(contentsOf: adrURL, encoding: .utf8)

        #expect(adrContent.contains("## Changelog"))
        #expect(adrContent.contains("--no-link-skills"))
        #expect(adrContent.contains("cobble doctor"))
        #expect(adrContent.contains("Command Line Tools"))

        let readmeURL = repoRoot.appendingPathComponent("README.md")
        let readmeContent = try String(contentsOf: readmeURL, encoding: .utf8)

        #expect(readmeContent.contains("scripts/install-macos.sh"))
        #expect(readmeContent.contains("--no-link-skills"))
        #expect(readmeContent.contains("cobble authorize"))
        #expect(readmeContent.contains("cobble doctor"))
        #expect(readmeContent.contains("Command Line Tools"))
    }
}
