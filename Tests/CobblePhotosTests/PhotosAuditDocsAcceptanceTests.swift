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

    @Test("Photos Shipped Skill documents scope/size query and unnamed clusters without removed features")
    func photosSkillDocumentsQueryAndClustersWithoutRemovedFeatures() throws {
        let skill = try String(
            contentsOf: PhotosCLITestHelper.repoRoot.appendingPathComponent("skills/photos/SKILL.md"),
            encoding: .utf8
        )
        let requiredTokens = [
            "--min-bytes", "--scope", "--shared", "--no-shared", "--max-bytes", "--sort",
            "--include-unnamed", "--unnamed-only", "--min-faces", "--samples", "faceBox",
            "Face Cluster", "Utilities → Duplicates", "Import Review"
        ]
        for token in requiredTokens {
            #expect(skill.contains(token), "Missing \(token) in skills/photos/SKILL.md")
        }
        for token in PhotosRemovedTokens.all + ["--verify-hash", "--include-perceptual", "--crop-size"] {
            #expect(!skill.contains(token), "Removed \(token) still in skills/photos/SKILL.md")
        }
        let lower = skill.lowercased()
        #expect(!lower.contains(["", "users", ""].joined(separator: "/")))
        #expect(!lower.contains("linear.app"))
        #expect(!lower.contains("osxphotos"))
    }

    @Test("README Photos section and CLI help omit duplicates, face crop export, search roots, and --dry-run")
    func readmeAndCLIHelpOmitRemovedPhotosFeatures() async throws {
        let readme = try String(
            contentsOf: PhotosCLITestHelper.repoRoot.appendingPathComponent("README.md"),
            encoding: .utf8
        )
        let start = try #require(readme.range(of: "## Browse, export, and curate Photos"))
        let end = try #require(readme.range(of: "\n## ", range: start.upperBound..<readme.endIndex))
        let photosSection = String(readme[start.lowerBound..<end.lowerBound])
        for token in ["--include-unnamed", "--sort size", "--scope"] {
            #expect(photosSection.contains(token), "Missing \(token) in README.md Photos section")
        }
        for token in PhotosRemovedTokens.all {
            #expect(!photosSection.contains(token), "Removed \(token) still in README.md Photos section")
        }
        #expect(!readme.contains("cobble photos duplicates"))
        #expect(!readme.lowercased().contains(["", "users", ""].joined(separator: "/")))
        #expect(!readme.lowercased().contains("linear.app"))

        let photosHelp = try await PhotosCLITestHelper.run(["photos", "--help"])
        #expect(photosHelp.exitCode == 0)
        #expect(!photosHelp.stdout.contains("duplicates"))

        let present: [[String]: [String]] = [
            ["photos", "query"]: ["--scope", "--shared", "--min-bytes", "--max-bytes", "--sort"],
            ["photos", "people"]: ["--include-unnamed", "--unnamed-only", "--min-faces", "--samples"],
            ["photos", "libraries"]: ["--library"],
            ["photos", "import"]: ["--no-pair"],
            ["photos", "edit"]: ["--caption"],
            ["photos", "album", "add"]: ["--ids-from"],
            ["photos", "album", "remove"]: ["--ids-from"]
        ]
        let absent: [[String]: [String]] = [
            ["photos", "people"]: ["--export-crops", "--crop-size", "--include-context"],
            ["photos", "libraries"]: ["--search-root"],
            ["photos", "import"]: ["--dry-run"],
            ["photos", "edit"]: ["--dry-run", "--title"],
            ["photos", "album", "create"]: ["--dry-run"],
            ["photos", "album", "add"]: ["--dry-run"],
            ["photos", "album", "remove"]: ["--dry-run"]
        ]
        for command in Set(present.keys).union(absent.keys) {
            let help = try await PhotosCLITestHelper.run(command + ["--help"])
            let name = command.joined(separator: " ")
            #expect(help.exitCode == 0)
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
    static let all = ["duplicates", "--export-crops", "--search-root", "--dry-run"]
}
