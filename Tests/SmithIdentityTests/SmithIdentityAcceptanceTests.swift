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
}
