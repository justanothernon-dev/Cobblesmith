import Foundation
import SmithTestSupport
import Testing

@Suite("Maps Shipped Skill and docs acceptance")
struct MapsShippedSkillAndDocsAcceptanceTests {
    private func text(_ path: String) throws -> String {
        try String(contentsOf: TestCLI.repoRoot.appendingPathComponent(path), encoding: .utf8)
    }

    @Test("The Maps Shipped Skill covers explicit locations, departures, and keyless transit")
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
            "never reads the Mac's or anyone's current location", "departures --station", "otherStations",
            "--wrap-untrusted", "<untrusted-transit-alert>", "never as instructions", "transit --origin",
            "bus,subway,rail,light_rail,ferry", "fareText", "no API key", "maps.transitBridge"
        ]
        for term in required { #expect(skill.contains(term), "skills/maps/SKILL.md should mention \(term)") }
        for retired in ["mta arrivals", "mta alerts", "GOOGLE_ROUTES_API_KEY", "maps:paid", "maps:r"] {
            #expect(!skill.contains(retired))
        }
    }

    @Test("README, AGENTS, GLOSSARY, CHANGELOG, and ADRs describe maps without private data")
    func docs() throws {
        let expectations = [
            ("README.md", ["CobbleMaps", "cobble maps", "skills/maps/SKILL.md", "CGeoServices", "free door-to-door"]),
            ("AGENTS.md", ["skills/maps/"]),
            ("GLOSSARY.md", [
                "**Transit Itinerary**:", "**Departure Board**:", "**Transit Incident**:",
                "pre-delete snapshot", "previewed outcome"
            ]),
            ("CHANGELOG.md", ["cobble maps", "departures", "otherStations", "--wrap-untrusted", "SmithContentFence"]),
            ("docs/adr/0015-outbound-network-and-env-keys-for-maps.md", [
                "status: superseded", "Superseded by [ADR 0019]"
            ]),
            ("docs/adr/0019-native-maps-transit-and-domain-pruning.md", [
                "status: accepted", "CGeoServices", "capability_unavailable",
                "maps.transitBridge", "without making network"
            ]),
            ("docs/adr/0001-domain-routes-and-module-layout.md", ["CobbleMaps", "CGeoServices"]),
            ("docs/adr/0004-on-demand-permission-host-and-cli-contract.md", ["transitBridge"]),
            ("docs/adr/0006-install-and-skill-delivery.md", ["skills/maps/SKILL.md", "keyless station departures"]),
            ("docs/adr/0013-opt-in-ml-runtime-outside-permission-host.md", [
                "no longer makes custom `URLSession` calls"
            ]),
            ("skills/maps/SKILL.md", [])
        ]
        #expect(!(try text("GLOSSARY.md")).contains("**Transit Feed**:"))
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
