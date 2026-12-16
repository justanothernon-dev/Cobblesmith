import Foundation
import Testing

extension CobblePhotosSuite.PhotosAuditDocsAcceptanceTests {
    @Test("GLOSSARY.md defines Face Cluster under Photos and stays public-safe")
    func glossaryDefinesFaceClusterUnderPhotos() throws {
        let glossary = try String(
            contentsOf: PhotosCLITestHelper.repoRoot.appendingPathComponent("GLOSSARY.md"),
            encoding: .utf8
        )
        let photosSection = try #require(glossary.range(of: "## Photos"))
        let remindersSection = try #require(glossary.range(of: "## Reminders"))
        let slice = String(glossary[photosSection.lowerBound..<remindersSection.lowerBound])
        #expect(slice.contains("**Face Cluster**"))
        #expect(!glossary.lowercased().contains(["", "users", ""].joined(separator: "/")))
        #expect(!glossary.lowercased().contains("linear.app"))
    }

    @Test("Photos Shipped Skill documents slim CLI and unnamed clusters without removed features")
    func photosSkillDocumentsListAndClustersWithoutRemovedFeatures() throws {
        let skill = try String(
            contentsOf: PhotosCLITestHelper.repoRoot.appendingPathComponent("skills/photos/SKILL.md"),
            encoding: .utf8
        )
        let requiredTokens = [
            "--min-bytes", "--scope", "--max-bytes", "--sort",
            "--kind unnamed", "--kind all", "--min-faces", "--samples", "faceBox",
            "Face Cluster", "Utilities → Duplicates", "Import Review",
            "--clear", "album list", "durationSeconds", "sizeBytes", "dimensions",
            "originalAvailability"
        ]
        for token in requiredTokens {
            #expect(skill.contains(token), "Missing \(token) in skills/photos/SKILL.md")
        }
        for token in PhotosRemovedTokens.all + ["--verify-hash", "--include-perceptual", "--crop-size"] {
            #expect(!skill.contains(token), "Removed \(token) still in skills/photos/SKILL.md")
        }
        #expect(skill.range(of: #"(?<![\w-])--all(?![\w-])"#, options: .regularExpression) == nil)
        let lower = skill.lowercased()
        #expect(!lower.contains(["", "users", ""].joined(separator: "/")))
        #expect(!lower.contains("linear.app"))
        #expect(!lower.contains("osxphotos"))
    }

    @Test("README Photos section and CLI help reflect slim 8-command surface and omit removed features")
    func readmeAndCLIHelpOmitRemovedPhotosFeatures() async throws {
        let readme = try String(
            contentsOf: PhotosCLITestHelper.repoRoot.appendingPathComponent("README.md"),
            encoding: .utf8
        )
        let start = try #require(readme.range(of: "## Browse, export, and curate Photos"))
        let end = try #require(readme.range(of: "\n## ", range: start.upperBound..<readme.endIndex))
        let photosSection = String(readme[start.lowerBound..<end.lowerBound])
        for token in ["--kind unnamed", "--sort size", "--scope", "cobble photos list"] {
            #expect(photosSection.contains(token), "Missing \(token) in README.md Photos section")
        }
        for token in PhotosRemovedTokens.all {
            #expect(!photosSection.contains(token), "Removed \(token) still in README.md Photos section")
        }
        #expect(!readme.contains("cobble photos duplicates"))
        #expect(!readme.lowercased().contains(["", "users", ""].joined(separator: "/")))
        #expect(!readme.lowercased().contains("linear.app"))

        try await Self.assertHelpFlags()
    }

    private static func assertHelpFlags() async throws {
        let photosHelp = try await PhotosCLITestHelper.run(["photos", "--help"])
        #expect(photosHelp.exitCode == 0)
        for absent in ["duplicates", "libraries", "query", "albums", "edit"] {
            #expect(!photosHelp.stdout.contains("  \(absent)"), "Removed subcommand \(absent) in photos --help")
        }
        let present: [[String]: [String]] = [
            ["photos", "list"]: ["--scope", "--min-bytes", "--max-bytes", "--sort", "--include-search-labels"],
            ["photos", "people"]: ["--kind", "--min-faces", "--samples"],
            ["photos", "import"]: ["--no-pair"],
            ["photos", "update"]: ["--caption", "--clear"],
            ["photos", "album", "list"]: ["--include-hidden"],
            ["photos", "album", "add"]: ["--ids-from"],
            ["photos", "album", "remove"]: ["--ids-from"]
        ]
        let absent: [[String]: [String]] = [
            ["photos", "list"]: ["--library", "--view", "--all", "--shared"],
            ["photos", "get"]: ["--library", "--view", "--compact"],
            ["photos", "people"]: ["--library", "--include-unnamed", "--unnamed-only", "--export-crops"],
            ["photos", "import"]: ["--library", "--dry-run"],
            ["photos", "update"]: [
                "--library", "--dry-run", "--title", "--clear-location", "--clear-caption", "--clear-keywords"
            ],
            ["photos", "album", "list"]: ["--library", "--view"],
            ["photos", "album", "create"]: ["--library", "--dry-run"],
            ["photos", "album", "add"]: ["--library", "--dry-run"],
            ["photos", "album", "remove"]: ["--library", "--dry-run"]
        ]
        for command in Set(present.keys).union(absent.keys) {
            let help = try await PhotosCLITestHelper.run(command + ["--help"])
            let name = command.joined(separator: " ")
            #expect(help.exitCode == 0, "\(name) --help failed: \(help.stderr)")
            for flag in present[command, default: []] {
                #expect(help.stdout.contains(flag), "Missing \(flag) in \(name) --help")
            }
            for flag in absent[command, default: []] {
                #expect(!help.stdout.contains(flag), "Removed \(flag) in \(name) --help")
            }
        }
    }
}

/// Tokens of retired Photos features that the Shipped Skill, README, and help must no longer mention.
enum PhotosRemovedTokens {
    static let all = [
        "duplicates", "--export-crops", "--search-root", "--dry-run",
        "--library", "--view", "--include-unnamed", "--unnamed-only",
        "--shared", "--no-shared",
        "--clear-location", "--clear-caption", "--clear-keywords",
        "cobble photos libraries", "cobble photos query", "cobble photos albums", "cobble photos edit"
    ]
}
