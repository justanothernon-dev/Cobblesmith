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

    @Test("Photos Shipped Skill documents duplicates, scope/size query, unnamed clusters, crop review, and triage")
    func photosSkillDocumentsAuditClustersCropReviewAndTriage() throws {
        let skill = try String(
            contentsOf: PhotosCLITestHelper.repoRoot.appendingPathComponent("skills/photos/SKILL.md"),
            encoding: .utf8
        )
        let requiredTokens = [
            "duplicates", "--verify-hash", "--include-perceptual", "--min-bytes", "--scope",
            "--shared", "--no-shared", "--max-bytes", "--sort",
            "--include-unnamed", "--unnamed-only", "--min-faces", "--samples", "--export-crops",
            "--crop-size", "--include-context",
            "Face Cluster", "Duplicate Review", "People to Name"
        ]
        for token in requiredTokens {
            #expect(skill.contains(token), "Missing \(token) in skills/photos/SKILL.md")
        }
        let lower = skill.lowercased()
        #expect(lower.contains("contact sheet") || lower.contains("html"))
        #expect(!lower.contains(["", "users", ""].joined(separator: "/")))
        #expect(!lower.contains("linear.app"))
        #expect(!lower.contains("osxphotos"))
    }

    @Test("README and CLI help stay aligned on duplicates, scope/size filters, and face crop export")
    func readmeAndCLIHelpCoverNewPhotosAuditCommands() async throws {
        let readme = try String(
            contentsOf: PhotosCLITestHelper.repoRoot.appendingPathComponent("README.md"),
            encoding: .utf8
        )
        for token in ["cobble photos duplicates", "--export-crops", "--include-unnamed", "--sort size", "--scope"] {
            #expect(readme.contains(token), "Missing \(token) in README.md")
        }
        #expect(!readme.lowercased().contains(["", "users", ""].joined(separator: "/")))
        #expect(!readme.lowercased().contains("linear.app"))

        let photosHelp = try await PhotosCLITestHelper.run(["photos", "--help"])
        #expect(photosHelp.exitCode == 0)
        #expect(photosHelp.stdout.contains("duplicates"))

        let dupHelp = try await PhotosCLITestHelper.run(["photos", "duplicates", "--help"])
        #expect(dupHelp.exitCode == 0)
        for flag in ["--verify-hash", "--include-perceptual", "--min-bytes", "--scope"] {
            #expect(dupHelp.stdout.contains(flag))
        }

        let queryHelp = try await PhotosCLITestHelper.run(["photos", "query", "--help"])
        #expect(queryHelp.exitCode == 0)
        for flag in ["--scope", "--shared", "--min-bytes", "--max-bytes", "--sort"] {
            #expect(queryHelp.stdout.contains(flag))
        }

        let peopleHelp = try await PhotosCLITestHelper.run(["photos", "people", "--help"])
        #expect(peopleHelp.exitCode == 0)
        let peopleFlags = [
            "--include-unnamed", "--unnamed-only", "--min-faces", "--samples", "--export-crops", "--crop-size"
        ]
        for flag in peopleFlags {
            #expect(peopleHelp.stdout.contains(flag))
        }
    }
}
