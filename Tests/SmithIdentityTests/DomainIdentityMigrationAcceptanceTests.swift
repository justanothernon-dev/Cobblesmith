import SmithTestSupport
import Foundation
import SmithIdentity
import Testing

@Suite("Domain Direct SmithIdentity Migration Acceptance")
struct DomainIdentityMigrationAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static let identitySymbols = [
        "ContactResolver",
        "ContactCard",
        "ContactLabeledPhone",
        "ContactLabeledEmail",
        "ContactStore",
        "LiveContactStore",
        "FixtureContactStore",
        "HandleResolution",
        "ContactsAccessStatus",
        "HandleKeys",
        "ContactQueryMatcher",
        "ContactQueryChannel",
        "ContactQueryMatch"
    ]

    @Test("Identity-consuming targets import SmithIdentity directly while Photos, Voice Memos and ML targets omit it")
    func domainTargetsImportSmithIdentityDirectlyAndIsolatedDomainsOmitIt() throws {
        let manifest = try String(contentsOf: repoRoot.appendingPathComponent("Package.swift"), encoding: .utf8)
        let isolatedTargets = [
            "CobbleMaps", "CobbleScreen", "CobbleScreenTests",
            "CobbleNotes", "CobbleNotesTests", "SmithVision", "SmithVisionTests",
            "CobblePhotos", "CobblePhotosTests", "SmithMLContract", "CobbleVoiceMemos", "CobbleAudioRuntime",
            "CobbleVoiceMemosTests", "CobbleAudioRuntimeTests"
        ]
        for isolated in isolatedTargets {
            let block = try extractTargetBlock(named: isolated, from: manifest)
            #expect(!block.contains("SmithIdentity"), "Unexpected SmithIdentity in \(isolated)")
            #expect(!block.contains("PhoneNumberKit"), "Unexpected PhoneNumberKit in \(isolated)")
        }

        let identityModules = [
            "Sources/CobbleMessages",
            "Sources/CobbleContacts",
            "Sources/CobbleCalendar",
            "Sources/CobbleReminders",
            "Sources/CobblePhone",
            "Sources/cobble"
        ]
        for relativeDir in identityModules {
            let files = try swiftFiles(in: repoRoot.appendingPathComponent(relativeDir, isDirectory: true))
            for file in files where file.lastPathComponent != "SQLiteChatStore+Writes.swift" {
                let source = try String(contentsOf: file, encoding: .utf8)
                let usesIdentity = Self.identitySymbols.contains { source.contains($0) }
                if usesIdentity {
                    #expect(
                        source.contains("import SmithIdentity"),
                        "Expected explicit import SmithIdentity in \(relativeDir)/\(file.lastPathComponent)"
                    )
                }
            }
        }

        let isolatedDirs = [
            "Sources/CobbleMaps", "Sources/CobbleScreen",
            "Sources/CobbleNotes", "Sources/SmithVision",
            "Sources/CobblePhotos", "Sources/SmithMLContract", "Sources/CobbleVoiceMemos",
            "Sources/CobbleAudioRuntime", "Sources/cobble-ml"
        ]
        for isolatedDir in isolatedDirs {
            let files = try swiftFiles(in: repoRoot.appendingPathComponent(isolatedDir, isDirectory: true))
            for file in files {
                let source = try String(contentsOf: file, encoding: .utf8)
                #expect(!source.contains("import SmithIdentity"))
                #expect(!source.contains("import PhoneNumberKit"))
            }
        }
    }

    private func swiftFiles(in directory: URL) throws -> [URL] {
        var found: [URL] = []
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            if url.pathExtension == "swift" {
                found.append(url)
            }
        }
        return found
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

    @Test("S-03: Messages drops SQLiteChatStore.normalizedHandle and normalizes Handles via warm ContactResolver")
    func s03_messagesUsesWarmRegionAwareContactResolver() throws {
        let writesSQLite = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/CobbleMessages/Writes/SQLiteChatStore+Writes.swift"),
            encoding: .utf8
        )
        #expect(!writesSQLite.contains("func normalizedHandle("))
        #expect(!writesSQLite.contains("canParseSamplePhoneNumber"))

        for relativePath in [
            "Sources/CobbleMessages/Reads/MessagesTargetMatching.swift",
            "Sources/CobbleMessages/Writes/MessagesWriteShared.swift"
        ] {
            let source = try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
            #expect(
                !source.contains("SQLiteChatStore.normalizedHandle"),
                "Stale normalizedHandle call in \(relativePath)"
            )
        }

        let gbResolver = ContactResolver(store: FixtureContactStore(status: .granted), defaultRegion: "GB")
        #expect(gbResolver.normalizeHandle("07400 123456") == "+447400123456")
        let usResolver = ContactResolver(store: FixtureContactStore(status: .granted), defaultRegion: "US")
        #expect(usResolver.normalizeHandle("(415) 555-0199") == "+14155550199")
    }
}
