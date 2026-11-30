import Foundation
import GrannyCore
import Testing

@Suite("Photos Stage 3 Native Shipped Skill, Docs, Notices, and Installer Packaging Acceptance")
struct PhotosStage3SkillAndDocsAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Native photos Shipped Skill replaces legacy osxphotos runtime and avoids duplicate repo skill links")
    func nativePhotosSkillIsPublicSafeAndReplacesLegacyOsxphotosRuntime() throws {
        let skillURL = repoRoot.appendingPathComponent("skills/photos/SKILL.md")
        #expect(FileManager.default.fileExists(atPath: skillURL.path))
        #expect(!FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent(".agents/skills/photos").path))
        #expect(!FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent(".claude/skills/photos").path))

        let text = try String(contentsOf: skillURL, encoding: .utf8)
        #expect(text.hasPrefix("---\n"))
        #expect(text.contains("name: photos"))
        #expect(text.contains("granny photos"))
        #expect(!text.lowercased().contains("osxphotos"))
        #expect(!text.lowercased().contains("uv tool"))
        #expect(!text.lowercased().contains("/users/"))
        #expect(!text.lowercased().contains("linear.app"))

        let requiredTokens = [
            "libraries", "query", "get", "albums", "people", "export", "import", "edit", "album",
            "preview", "current", "original", "--download",
            "--no-pair", "sha256", "metadata", "--allow-duplicate", "--dry-run",
            "macos_27_required", "--caption", "unsupported_field", "--title",
            "album create", "album add", "album remove"
        ]
        for token in requiredTokens {
            #expect(text.contains(token), "Missing \(token) in skills/photos/SKILL.md")
        }
    }

    @Test("README, granny-setup, and THIRD_PARTY_NOTICES document GrannyPhotos and all 8 upstream donors")
    func readmeSetupSkillAndThirdPartyNoticesCoverGrannyPhotosAndDonors() throws {
        let readme = try String(contentsOf: repoRoot.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(readme.contains("GrannyPhotos"))
        #expect(readme.contains("granny photos"))
        #expect(readme.contains("skills/photos/SKILL.md"))
        #expect(!readme.lowercased().contains("/users/"))
        #expect(!readme.lowercased().contains("linear.app"))

        let setupSkill = try String(
            contentsOf: repoRoot.appendingPathComponent("skills/granny-setup/SKILL.md"),
            encoding: .utf8
        )
        #expect(setupSkill.contains("granny authorize"))
        #expect(setupSkill.contains("Photos"))
        #expect(!setupSkill.lowercased().contains("/users/"))

        let notices = try String(contentsOf: repoRoot.appendingPathComponent("THIRD_PARTY_NOTICES.md"), encoding: .utf8)
        let requiredNotices = [
            "RhetTbull/osxphotos", "v0.78.1",
            "tijs/ladder", "e48e8e800596bbb7529cd6b279bd76cf5dbc3f7a", "Tijs Teulings", "PhotosPathSafety.swift",
            "CVERInc/snapsift", "eac9a97cf9c7bd346d57bed03392e5997bd80f89",
            "chrischall/swift-photos-automation", "a98a692c663a972e2369fd450c1ceb4146cea5ff",
            "albireo3754/photosindex-macos", "440679580fb3bf9d2ede31cb2be3858e0ae3195a",
            "maximbilan/photos-macos-mcp", "473003d1ff5d76f760f839554168b46b68dbf72c",
            "evg4b/PhotosImportChecker", "46f6f44f24b09036f38712bef4469e825f855e37",
            "abentele/PhotosExporter", "4e87eecb305727aebe8ec5c16ff6b3e60f25b81f"
        ]
        for token in requiredNotices {
            #expect(notices.contains(token), "Missing \(token) in THIRD_PARTY_NOTICES.md")
        }
        #expect(!notices.lowercased().contains("/users/"))
        #expect(!notices.lowercased().contains("linear.app"))
    }

    @Test("Installer bundles native photos Shipped Skill into Granny.app and honors --no-link-skills")
    func installerBundlesNativePhotosSkillAndRespectsNoLinkSkills() async throws {
        guard let binDir = Stage3PackagingSupport.prebuiltBinDir(repoRoot: repoRoot) else {
            Issue.record("Expected built granny binary before Stage 3 installer check")
            return
        }
        let standaloneHome = try Stage3PackagingSupport.makeTempHome(prefix: "granny-s3-standalone")
        defer { try? FileManager.default.removeItem(at: standaloneHome) }
        try await Stage3PackagingSupport.runInstaller(
            repoRoot: repoRoot, binDir: binDir, home: standaloneHome, extraArgs: []
        )

        let bundledRel = "Applications/Granny.app/Contents/Resources/skills/photos/SKILL.md"
        let bundled = standaloneHome.appendingPathComponent(bundledRel)
        let bundledText = try String(contentsOf: bundled, encoding: .utf8)
        #expect(bundledText.contains("granny photos"))
        #expect(!bundledText.lowercased().contains("osxphotos"))
        for dir in [".agents/skills/photos", ".claude/skills/photos"] {
            let dest = try FileManager.default.destinationOfSymbolicLink(
                atPath: standaloneHome.appendingPathComponent(dir).path
            )
            #expect(dest.contains("Granny.app/Contents/Resources/skills/photos"))
        }

        let pluginHome = try Stage3PackagingSupport.makeTempHome(prefix: "granny-s3-plugin")
        defer { try? FileManager.default.removeItem(at: pluginHome) }
        try await Stage3PackagingSupport.runInstaller(
            repoRoot: repoRoot, binDir: binDir, home: pluginHome, extraArgs: ["--no-link-skills"]
        )
        #expect(FileManager.default.fileExists(
            atPath: pluginHome.appendingPathComponent(bundledRel).path
        ))
        let pluginAgents = pluginHome.appendingPathComponent(".agents/skills/photos").path
        let pluginClaude = pluginHome.appendingPathComponent(".claude/skills/photos").path
        #expect(!FileManager.default.fileExists(atPath: pluginAgents))
        #expect(!FileManager.default.fileExists(atPath: pluginClaude))
    }
}

private enum Stage3PackagingSupport {
    static func prebuiltBinDir(repoRoot: URL) -> URL? {
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/granny"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/granny")
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }?.deletingLastPathComponent()
    }

    static func makeTempHome(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func runInstaller(repoRoot: URL, binDir: URL, home: URL, extraArgs: [String]) async throws {
        let result: (Int32, String) = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/bin/bash")
                    let scriptPath = repoRoot.appendingPathComponent("scripts/install-macos.sh").path
                    proc.arguments = [scriptPath, "--sign-identity", "-"] + extraArgs
                    var env = ProcessInfo.processInfo.environment
                    env["HOME"] = home.path
                    env["GRANNY_PREBUILT_BIN_DIR"] = binDir.path
                    env["GRANNY_SKIP_LAUNCHSERVICES_SMOKE"] = "1"
                    let localBin = home.appendingPathComponent(".local/bin").path
                    env["PATH"] = "\(localBin):/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
                    proc.environment = env
                    let errPipe = Pipe()
                    proc.standardOutput = FileHandle.nullDevice
                    proc.standardError = errPipe
                    try proc.run()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    let errString = String(data: errData, encoding: .utf8) ?? ""
                    continuation.resume(returning: (proc.terminationStatus, errString))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        #expect(result.0 == 0, "Installer failed: \(result.1)")
    }
}
