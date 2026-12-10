import Foundation
import Testing

@Suite("Screen Shipped Skill and documentation")
struct ScreenShippedSkillAndDocsAcceptanceTests {
    @Test("S-09 the Screen skill describes the hosted capture and replay commands")
    func skillExplainsCommandsAndPrivacy() throws {
        let skill = try contents("skills/screen/SKILL.md")
        #expect(skill.contains("name: screen"))
        for required in [
            "screen windows", "screen capture", "screen record", "--extract-document", "--wrap-untrusted",
            "buffer start", "buffer status", "buffer export", "buffer stop", "--include-offscreen",
            "screen.excludeApps", "password managers", "minimized window", "cobble stop-host"
        ] {
            #expect(skill.contains(required), "Missing Screen skill guidance: \(required)")
        }
        #expect(!skill.contains("screen:r"))
    }

    @Test("S-09 repository documentation and ADR changelogs include the Screen domain")
    func documentationIncludesScreen() throws {
        let files = [
            ("README.md", "CobbleScreen"),
            ("AGENTS.md", "skills/screen/"),
            ("GLOSSARY.md", "Replay Buffer"),
            ("CHANGELOG.md", "CobbleScreen"),
            ("docs/adr/0001-domain-routes-and-module-layout.md", "CobbleScreen"),
            ("docs/adr/0004-on-demand-permission-host-and-cli-contract.md", "hasActiveBackgroundWork"),
            ("docs/adr/0006-install-and-skill-delivery.md", "skills/screen/")
        ]
        for (file, marker) in files {
            let document = try contents(file)
            #expect(document.contains(marker), "\(file) does not describe \(marker)")
        }
    }

    @Test("S-07 live video capture disables the microphone")
    func backendExplicitlyDisablesMicrophone() throws {
        let text = try contents("Sources/CobbleScreen/ScreenVideoBackend.swift")
        #expect(text.range(of: #"\.captureMicrophone\s*=\s*false\b"#, options: .regularExpression) != nil)
        #expect(text.range(of: #"\.captureMicrophone\s*=\s*true\b"#, options: .regularExpression) == nil)
    }

    private func contents(_ relative: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }
}
