import SmithTestSupport
import Foundation
import SmithIdentity
import Testing

@Suite("SmithIdentity Contact Resolution Acceptance")
struct SmithIdentityAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Manifest exposes SmithIdentity product with PhoneNumberKit and normalizes sample Handles")
    func manifestAndPhoneNormalizationHold() throws {
        let manifest = try String(contentsOf: repoRoot.appendingPathComponent("Package.swift"), encoding: .utf8)
        #expect(manifest.contains(#".library(name: "SmithIdentity", targets: ["SmithIdentity"])"#))
        #expect(SmithIdentity.canParseSamplePhoneNumber("(415) 555-2671") == "+14155552671")
    }

    @Test("ContactResolver resolves unique Handles, withholds ambiguous cards, and surfaces typed errors")
    func contactResolverResolvesAndWithholdsAmbiguity() throws {
        let cards = [
            ContactCard(
                id: "card-taylor",
                displayName: "Taylor Morgan",
                givenName: "Taylor",
                familyName: "Morgan",
                nickname: "Tay",
                phoneHandles: ["(415) 555-0142"],
                emailHandles: ["Taylor@Example.com"]
            ),
            ContactCard(
                id: "card-jordan-1",
                displayName: "Jordan Lee",
                givenName: "Jordan",
                familyName: "Lee",
                phoneHandles: ["+1 415 555 0199"]
            ),
            ContactCard(
                id: "card-jordan-2",
                displayName: "Jordan Patel",
                givenName: "Jordan",
                familyName: "Patel",
                phoneHandles: ["+1 415 555 0199"]
            )
        ]
        let store = FixtureContactStore(status: .granted, cards: cards)
        let resolver = ContactResolver(store: store, defaultRegion: "US")

        let unique = try resolver.resolveHandle("+14155550142")
        #expect(unique.contact?.id == "card-taylor")
        #expect(unique.displayNameOrHandle == "Taylor Morgan")

        let duplicate = try resolver.resolveHandle("+14155550199")
        #expect(duplicate.contact == nil)

        let byNickname = try resolver.resolveByName("tay")
        #expect(byNickname.id == "card-taylor")

        do {
            _ = try resolver.resolveByName("Jordan")
            Issue.record("Expected ambiguous_target error when multiple Contact Cards match")
        } catch let error as SmithError {
            #expect(error.code == "ambiguous_target")
            #expect(error.exitCode == .ambiguousTarget)
            #expect(error.candidates?.count == 2)
        }
    }

    @Test("S-13: PhoneNumberKit stays pinned at 5.0.15 and the hand-rolled NANP parser is gone")
    func phoneNumberKitPinAndNoCustomParser() throws {
        #expect(try PackagePins.resolvedVersion(identity: "phonenumberkit", repoRoot: repoRoot) == "5.0.15")
        let catalog = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/SmithIdentity/ContactCatalog.swift"),
            encoding: .utf8
        )
        #expect(!catalog.contains("nanpNumber"))
        #expect(!catalog.contains("parseFormattedTenDigits"))
        let identity = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/SmithIdentity/SmithIdentity.swift"),
            encoding: .utf8
        )
        #expect(identity.contains("LiveSystemEnvironment.phoneNumberMetadataBundle(in:"))
        #expect(!identity.contains("PhoneNumberKit_PhoneNumberKit.bundle"))
    }

    @Test("S-13: Metadata packaged in an app's Contents/Resources loads without the module fallback")
    func packagedMetadataBundleLoads() async throws {
        let builtBundle = try await TestCLI.buildIfMissing().deletingLastPathComponent()
            .appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle", isDirectory: true)
        try #require(FileManager.default.fileExists(atPath: builtBundle.path), "PhoneNumberKit resources not built")
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-pnk-app-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Fixture.app", isDirectory: true)
        let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
        <key>CFBundleIdentifier</key><string>dev.cobblesmith.Fixture</string>
        </dict></plist>
        """.utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try FileManager.default.copyItem(
            at: builtBundle, to: resources.appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle")
        )

        let bundle = try #require(Bundle(url: app))
        let located = try #require(LiveSystemEnvironment.phoneNumberMetadataBundle(in: bundle))
        #expect(located.bundleURL.standardizedFileURL.path.hasPrefix(resources.standardizedFileURL.path))
        #expect(SmithIdentity.canParseSamplePhoneNumber(
            "(415) 555-0142", in: bundle, allowModuleFallback: false
        ) == "+14155550142")
    }
}
