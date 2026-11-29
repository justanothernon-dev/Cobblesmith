import Foundation
import GrannyCore
import Testing

@Suite("Installer Acceptance")
struct InstallerAcceptanceTests {
    @Test("Packaging Info.plist and Granny.entitlements carry required LSUIElement, usage strings, and TCC keys")
    func packagingMetadataIsPublicSafeAndComplete() throws {
        let infoURL = InstallerTestHarness.repoRoot.appendingPathComponent("Packaging/Info.plist")
        let entURL = InstallerTestHarness.repoRoot.appendingPathComponent("Packaging/Granny.entitlements")

        #expect(FileManager.default.fileExists(atPath: infoURL.path))
        #expect(FileManager.default.fileExists(atPath: entURL.path))

        let infoData = try Data(contentsOf: infoURL)
        let infoPlist = try PropertyListSerialization.propertyList(
            from: infoData,
            options: [],
            format: nil
        ) as? [String: Any]

        #expect(infoPlist?["LSUIElement"] as? Bool == true)
        #expect(infoPlist?["CFBundleIdentifier"] as? String == "dev.grannyswift.Granny")
        #expect(infoPlist?["CFBundleExecutable"] as? String == "granny")
        #expect((infoPlist?["NSContactsUsageDescription"] as? String)?.isEmpty == false)
        let hasCalendarsDesc = (infoPlist?["NSCalendarsFullAccessUsageDescription"] as? String)?.isEmpty == false
            || (infoPlist?["NSCalendarsUsageDescription"] as? String)?.isEmpty == false
        #expect(hasCalendarsDesc)
        #expect((infoPlist?["NSAppleEventsUsageDescription"] as? String)?.isEmpty == false)
        #expect((infoPlist?["NSSystemAdministrationUsageDescription"] as? String)?.isEmpty == false)

        let entData = try Data(contentsOf: entURL)
        let entPlist = try PropertyListSerialization.propertyList(
            from: entData,
            options: [],
            format: nil
        ) as? [String: Any]

        #expect(entPlist?["com.apple.security.personal-information.addressbook"] as? Bool == true)
        #expect(entPlist?["com.apple.security.personal-information.calendars"] as? Bool == true)
        #expect(entPlist?["com.apple.security.automation.apple-events"] as? Bool == true)
    }

    @Test("Installer stages Granny.app, resolves PhoneNumberKit bundle, links skills, and prints PATH hint")
    func installerStagesBundleResolvesResourcesAndLinksSkills() throws {
        let tempHome = try InstallerTestHarness.makeTempDirectory(prefix: "granny-install-home")
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let binDir = try InstallerTestHarness.locateBuiltBinDirectory()
        let run = try InstallerTestHarness.runInstaller(
            home: tempHome,
            prebuiltBinDir: binDir,
            arguments: ["--sign-identity", "-"],
            includeLocalBinOnPath: false
        )

        #expect(run.exitCode == 0, "Installer stderr: \(run.stderr)")
        #expect((run.stdout + run.stderr).contains(".local/bin"))

        let appURL = tempHome.appendingPathComponent("Applications/Granny.app", isDirectory: true)
        let appBinary = appURL.appendingPathComponent("Contents/MacOS/granny")
        let appInfo = appURL.appendingPathComponent("Contents/Info.plist")
        let appPhoneBundle = appURL.appendingPathComponent(
            "Contents/Resources/PhoneNumberKit_PhoneNumberKit.bundle"
        )
        let appPhotosSkill = appURL.appendingPathComponent("Contents/Resources/skills/photos/SKILL.md")
        let cliLauncher = tempHome.appendingPathComponent(".local/bin/granny")

        #expect(FileManager.default.isExecutableFile(atPath: appBinary.path))
        #expect(FileManager.default.fileExists(atPath: appInfo.path))
        #expect(FileManager.default.fileExists(atPath: appPhoneBundle.path))
        #expect(FileManager.default.fileExists(atPath: appPhotosSkill.path))
        #expect(FileManager.default.isExecutableFile(atPath: cliLauncher.path))

        let agentsSkill = tempHome.appendingPathComponent(".agents/skills/photos")
        let claudeSkill = tempHome.appendingPathComponent(".claude/skills/photos")
        let agentsTarget = try FileManager.default.destinationOfSymbolicLink(atPath: agentsSkill.path)
        let claudeTarget = try FileManager.default.destinationOfSymbolicLink(atPath: claudeSkill.path)
        #expect(agentsTarget.contains("Granny.app/Contents/Resources/skills/photos"))
        #expect(claudeTarget.contains("Granny.app/Contents/Resources/skills/photos"))

        let doctorDirect = try InstallerTestHarness.runProcess(
            executable: cliLauncher,
            arguments: ["doctor", "--direct"],
            home: tempHome
        )
        #expect(doctorDirect.exitCode == 0)
        let doctorJSON = try JSONSerialization.jsonObject(
            with: Data(doctorDirect.stdout.utf8)
        ) as? [String: Any]
        let firstResult = (doctorJSON?["results"] as? [[String: Any]])?.first
        #expect(firstResult?["executionMode"] as? String == "direct")
        #expect(firstResult?["phoneNumberMetadataReady"] as? Bool == true)
    }

    @Test("Installer preserves foreign symlinks and real folders and honors --no-link-skills")
    func installerPreservesUnownedSkillPathsAndHonorsNoLinkSkills() throws {
        let tempHome = try InstallerTestHarness.makeTempDirectory(prefix: "granny-safe-links")
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let realSkillDir = tempHome.appendingPathComponent(".agents/skills/photos", isDirectory: true)
        try FileManager.default.createDirectory(at: realSkillDir, withIntermediateDirectories: true)
        let markerURL = realSkillDir.appendingPathComponent("keep.txt")
        try Data("user-owned".utf8).write(to: markerURL)

        let claudeSkillsParent = tempHome.appendingPathComponent(".claude/skills", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeSkillsParent, withIntermediateDirectories: true)
        let foreignTarget = tempHome.appendingPathComponent("foreign-photos-skill", isDirectory: true)
        try FileManager.default.createDirectory(at: foreignTarget, withIntermediateDirectories: true)
        let foreignLink = claudeSkillsParent.appendingPathComponent("photos")
        try FileManager.default.createSymbolicLink(atPath: foreignLink.path, withDestinationPath: foreignTarget.path)

        let binDir = try InstallerTestHarness.locateBuiltBinDirectory()
        let run = try InstallerTestHarness.runInstaller(
            home: tempHome,
            prebuiltBinDir: binDir,
            arguments: ["--sign-identity", "-"],
            includeLocalBinOnPath: true
        )
        #expect(run.exitCode == 0)
        #expect(FileManager.default.fileExists(atPath: markerURL.path))
        let preservedDest = try FileManager.default.destinationOfSymbolicLink(atPath: foreignLink.path)
        #expect(preservedDest == foreignTarget.path)
        #expect((run.stdout + run.stderr).lowercased().contains("skip"))

        let noLinkHome = try InstallerTestHarness.makeTempDirectory(prefix: "granny-nolink-home")
        defer { try? FileManager.default.removeItem(at: noLinkHome) }

        let noLinkRun = try InstallerTestHarness.runInstaller(
            home: noLinkHome,
            prebuiltBinDir: binDir,
            arguments: ["--no-link-skills", "--sign-identity", "-"],
            includeLocalBinOnPath: true
        )
        #expect(noLinkRun.exitCode == 0)
        #expect(FileManager.default.fileExists(
            atPath: noLinkHome.appendingPathComponent("Applications/Granny.app").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: noLinkHome.appendingPathComponent(".agents/skills/photos").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: noLinkHome.appendingPathComponent(".claude/skills/photos").path
        ))
    }

    @Test("Installer refuses to silently downgrade an existing certificate-signed Granny.app to ad-hoc")
    func installerRefusesAdHocDowngradeOnCertificateSignedApp() throws {
        let tempHome = try InstallerTestHarness.makeTempDirectory(prefix: "granny-nodowngrade")
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let appMacOS = tempHome.appendingPathComponent("Applications/Granny.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: appMacOS, withIntermediateDirectories: true)
        let certSignedBinary = appMacOS.appendingPathComponent("granny")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: certSignedBinary)
        let infoURL = tempHome.appendingPathComponent("Applications/Granny.app/Contents/Info.plist")
        let minimalPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>CFBundleExecutable</key><string>granny</string>
        <key>CFBundleIdentifier</key><string>dev.grannyswift.Granny</string>
        </dict></plist>
        """
        try Data(minimalPlist.utf8).write(to: infoURL)

        let binDir = try InstallerTestHarness.locateBuiltBinDirectory()
        let downgradeRun = try InstallerTestHarness.runInstaller(
            home: tempHome,
            prebuiltBinDir: binDir,
            arguments: ["--sign-identity", "-"],
            includeLocalBinOnPath: true
        )

        #expect(downgradeRun.exitCode != 0)
        let codesignCheck = try InstallerTestHarness.runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/codesign"),
            arguments: ["-dv", tempHome.appendingPathComponent("Applications/Granny.app").path],
            home: tempHome
        )
        let combinedCodesign = codesignCheck.stdout + codesignCheck.stderr
        #expect(!combinedCodesign.contains("Signature=adhoc"))
    }
}

private enum InstallerTestHarness {
    struct RunOutput {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func locateBuiltBinDirectory() throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug"),
            repoRoot.appendingPathComponent(".build/debug")
        ]
        for candidate in candidates {
            let bin = candidate.appendingPathComponent("granny")
            let bundle = candidate.appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle")
            if FileManager.default.isExecutableFile(atPath: bin.path),
               FileManager.default.fileExists(atPath: bundle.path) {
                return candidate
            }
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["swift", "build", "--product", "granny"]
        proc.currentDirectoryURL = repoRoot
        try proc.run()
        proc.waitUntilExit()
        for candidate in candidates {
            let bin = candidate.appendingPathComponent("granny")
            let bundle = candidate.appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle")
            if FileManager.default.isExecutableFile(atPath: bin.path),
               FileManager.default.fileExists(atPath: bundle.path) {
                return candidate
            }
        }
        throw GrannyError(code: "missing_bin_dir", message: "Could not locate built granny and PhoneNumberKit bundle")
    }

    static func runInstaller(
        home: URL,
        prebuiltBinDir: URL,
        arguments: [String],
        includeLocalBinOnPath: Bool
    ) throws -> RunOutput {
        let scriptURL = repoRoot.appendingPathComponent("scripts/install-macos.sh")
        guard FileManager.default.fileExists(atPath: scriptURL.path) else {
            throw GrannyError(code: "installer_missing", message: "scripts/install-macos.sh does not exist")
        }
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        env["GRANNY_PREBUILT_BIN_DIR"] = prebuiltBinDir.path
        env["GRANNY_SKIP_LAUNCHSERVICES_SMOKE"] = "1"
        let basePath = "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if includeLocalBinOnPath {
            env["PATH"] = "\(home.appendingPathComponent(".local/bin").path):\(basePath)"
        } else {
            env["PATH"] = basePath
        }
        return try runProcess(
            executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: [scriptURL.path] + arguments,
            home: home,
            environmentOverride: env
        )
    }

    static func runProcess(
        executable: URL,
        arguments: [String],
        home: URL,
        environmentOverride: [String: String]? = nil
    ) throws -> RunOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var env = environmentOverride ?? ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        process.waitUntilExit()

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        return RunOutput(
            exitCode: process.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }
}
