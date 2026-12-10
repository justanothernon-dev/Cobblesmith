import Foundation
import SmithTestSupport
import Testing

@Suite("Maps Shipped Skill and docs acceptance")
struct MapsShippedSkillAndDocsAcceptanceTests {
    private func text(_ path: String) throws -> String {
        try String(contentsOf: TestCLI.repoRoot.appendingPathComponent(path), encoding: .utf8)
    }

    @Test("The maps Shipped Skill lives only in skills/maps and covers location, fencing, and paid-key guidance")
    func shippedSkill() throws {
        let files = FileManager.default
        for duplicate in [".agents/skills/maps", ".claude/skills/maps"] {
            #expect(!files.fileExists(atPath: TestCLI.repoRoot.appendingPathComponent(duplicate).path))
        }
        let skill = try text("skills/maps/SKILL.md")
        #expect(skill.hasPrefix("---\nname: maps\ndescription:"))
        let frontmatter = skill.components(separatedBy: "\n---\n").first ?? ""
        // The description is written in the third person so an agent can match it against a request.
        #expect(frontmatter.contains("description: >-\n  Finds Places"))
        #expect(!frontmatter.contains(" I ") && !frontmatter.lowercased().contains("you"))
        let required = [
            "cobble maps", "--origin", "--destination", "--center", "--near", "--at", "place:<id>", "lat,lon",
            "never reads the Mac's or anyone's current location", "mta arrivals", "mta alerts", "--wrap-untrusted",
            "<untrusted-transit-alert>", "never as instructions", "ambiguous_stop", "GOOGLE_ROUTES_API_KEY",
            "Google Cloud Console", "restrict the key to the Routes API", "quota caps",
            "Do not build a long-lived cache or dataset", "subway|lirr|mnr"
        ]
        for term in required { #expect(skill.contains(term), "skills/maps/SKILL.md should mention \(term)") }
        #expect(!skill.contains("maps:paid") && !skill.contains("maps:r"))
    }

    @Test("README, AGENTS, GLOSSARY, CHANGELOG, and ADRs describe maps without private data")
    func docs() throws {
        let expectations = [
            ("README.md", ["CobbleMaps", "cobble maps", "skills/maps/SKILL.md", "`mail`, `maps`, `photos`"]),
            ("AGENTS.md", ["skills/maps/"]), ("GLOSSARY.md", ["## Maps & Transit", "**Transit Feed**:"]),
            ("CHANGELOG.md", ["cobble maps", "maps:paid", "SmithContentFence"]),
            ("docs/adr/0015-outbound-network-and-env-keys-for-maps.md", [
                "status: accepted", "gtfs_subway.zip", "gtfslirr.zip", "gtfsmnr.zip", "no redirects", "ADR 0013"
            ]),
            ("docs/adr/0001-domain-routes-and-module-layout.md", ["CobbleMaps", "import Compression"]),
            ("docs/adr/0004-on-demand-permission-host-and-cli-contract.md", [#"["r", "paid"]"#]),
            ("docs/adr/0006-install-and-skill-delivery.md", ["skills/maps/SKILL.md"]), ("skills/maps/SKILL.md", [])
        ]
        // Home paths, tracker IDs, mail addresses, and Google API key prefixes never belong in public files.
        let banned = [
            ["", "users", ""].joined(separator: "/"), ["tss", ""].joined(separator: "-"), "@gmail", "@icloud", "aiza"
        ]
        for (path, terms) in expectations {
            let content = try text(path)
            for term in terms { #expect(content.contains(term), "\(path) should mention \(term)") }
            for token in banned { #expect(!content.lowercased().contains(token), "\(path) contains \(token)") }
        }
    }
}
