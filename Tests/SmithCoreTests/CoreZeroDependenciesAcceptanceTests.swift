import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("SmithCore Zero External Dependencies and Binary CoreML Boundary Acceptance")
struct CoreZeroDependenciesAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("SmithCore declares zero external or identity dependencies and contains zero identity shims")
    func smithCoreHasZeroDependenciesAndZeroIdentityShims() throws {
        let manifest = try String(contentsOf: repoRoot.appendingPathComponent("Package.swift"), encoding: .utf8)
        let coreBlock = try extractTargetBlock(named: "SmithCore", from: manifest)
        #expect(!coreBlock.contains("PhoneNumberKit"))
        #expect(!coreBlock.contains("SmithIdentity"))
        #expect(!coreBlock.contains("SmithPrimitives"))
        #expect(!manifest.contains(#"name: "SmithPrimitives""#))
        let primitivesPath = repoRoot.appendingPathComponent("Sources/SmithPrimitives").path
        #expect(!FileManager.default.fileExists(atPath: primitivesPath))

        let packageCount = manifest.components(separatedBy: ".package(url:").count - 1
        #expect(packageCount == 9)

        let coreDir = repoRoot.appendingPathComponent("Sources/SmithCore", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: coreDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("import PhoneNumberKit"), "Unexpected PhoneNumberKit in \(file.lastPathComponent)")
            #expect(!text.contains("import SmithIdentity"), "Unexpected SmithIdentity in \(file.lastPathComponent)")
            #expect(!text.contains("import Contacts"), "Unexpected Contacts in \(file.lastPathComponent)")
            #expect(!text.contains("import Vision"), "Unexpected Vision in \(file.lastPathComponent)")
            #expect(!text.contains("canParseSamplePhoneNumber"), "Unexpected shim in \(file.lastPathComponent)")
        }

        let notices = try String(
            contentsOf: repoRoot.appendingPathComponent("THIRD_PARTY_NOTICES.md"),
            encoding: .utf8
        )
        #expect(notices.contains("SmithIdentity"))
        #expect(notices.contains("TopoText"))
    }

    @Test("Built cobble executable links CobbleNotes and SmithVision with zero direct CoreML.framework load commands")
    func cobbleBinaryHasZeroDirectCoreMLLoadCommands() async throws {
        guard let binary = try await locateCobbleBinary() else {
            Issue.record("Built cobble executable could not be located for otool -L verification.")
            return
        }
        let otool = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/otool"),
            arguments: ["-L", binary.path],
            standardInput: .nullDevice
        )
        #expect(otool.exitCode == 0)
        #expect(!otool.stdout.contains("CoreML.framework"))
        #expect(!otool.stdout.contains("FluidAudio"))
    }

    private func locateCobbleBinary() async throws -> URL? {
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/cobble"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/cobble")
        ]
        for url in candidates where FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        _ = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--product", "cobble"],
            workingDirectory: repoRoot
        )
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    @Test("S-01: CobblePhone declares zero ML or external package dependencies and records mattt/iMCP donor notices")
    func cobblePhoneHasZeroMLDependenciesAndRecordsDonorNotices() throws {
        let manifest = try String(contentsOf: repoRoot.appendingPathComponent("Package.swift"), encoding: .utf8)
        let phoneBlock = try extractTargetBlock(named: "CobblePhone", from: manifest)
        #expect(phoneBlock.contains(#""SmithCore""#))
        #expect(phoneBlock.contains(#""SmithSQLite""#))
        #expect(phoneBlock.contains(#""SmithIdentity""#))
        for forbidden in [
            "FluidAudio", "CoreML", "CobbleMLModels", "CobbleAudioRuntime",
            "CobbleModelListener", "Hummingbird", "MultipartKit", "TSRP", ".product("
        ] {
            #expect(!phoneBlock.contains(forbidden), "Unexpected dependency \(forbidden) in CobblePhone")
        }

        let notices = try String(
            contentsOf: repoRoot.appendingPathComponent("THIRD_PARTY_NOTICES.md"),
            encoding: .utf8
        )
        let donors = try String(
            contentsOf: repoRoot.appendingPathComponent("UPSTREAM_DONORS.md"),
            encoding: .utf8
        )
        #expect(notices.contains("mattt/iMCP"))
        #expect(notices.contains("7afac2669d005fa37351c498ec8bdf04e9d1b7c5"))
        #expect(donors.contains("mattt/iMCP"))
        #expect(donors.contains("7afac2669d005fa37351c498ec8bdf04e9d1b7c5"))
    }

    private func extractTargetBlock(named targetName: String, from manifest: String) throws -> String {
        let marker = "name: \"\(targetName)\""
        guard let markerRange = manifest.range(of: marker) else {
            throw NSError(domain: "Manifest", code: 1)
        }
        let prefix = manifest[..<markerRange.lowerBound]
        guard let openIndex = prefix.lastIndex(of: "(") else {
            throw NSError(domain: "Manifest", code: 2)
        }
        var depth = 0
        var cursor = openIndex
        while cursor < manifest.endIndex {
            let char = manifest[cursor]
            if char == "(" { depth += 1 }
            if char == ")" {
                depth -= 1
                if depth == 0 {
                    return String(manifest[openIndex...cursor])
                }
            }
            cursor = manifest.index(after: cursor)
        }
        throw NSError(domain: "Manifest", code: 3)
    }
}
