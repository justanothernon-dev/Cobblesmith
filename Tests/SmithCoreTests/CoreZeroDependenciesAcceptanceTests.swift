import Foundation
import SmithCore
import Testing

@Suite("SmithCore Zero External Dependencies Contract Acceptance")
struct CoreZeroDepsAcceptanceTests {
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

        let coreDir = repoRoot.appendingPathComponent("Sources/SmithCore", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: coreDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("import PhoneNumberKit"), "Unexpected PhoneNumberKit in \(file.lastPathComponent)")
            #expect(!text.contains("import SmithIdentity"), "Unexpected SmithIdentity in \(file.lastPathComponent)")
            #expect(!text.contains("import Contacts"), "Unexpected Contacts in \(file.lastPathComponent)")
            #expect(!text.contains("canParseSamplePhoneNumber"), "Unexpected shim in \(file.lastPathComponent)")
        }

        let notices = try String(
            contentsOf: repoRoot.appendingPathComponent("THIRD_PARTY_NOTICES.md"),
            encoding: .utf8
        )
        #expect(notices.contains("SmithIdentity"))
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
