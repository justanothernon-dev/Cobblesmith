import Foundation
import SmithIdentity
import SmithTestSupport
import Testing

@Suite("SmithIdentity Bidirectional Foreign-Number Collision Lock (S-13)")
struct IdentityForeignCollisionLockTests {
    @Test("S-13: Foreign-country numbers with matching 10-digit suffix never collide in lookup or index directions")
    func foreignCountryNumbersNeverCollideBidirectionally() throws {
        let usCard = ContactCard(
            id: "c-us",
            displayName: "Casey Domestic",
            phoneHandles: ["+1 (415) 555-0101"]
        )
        let foreignCard = ContactCard(
            id: "c-foreign",
            displayName: "Morgan Overseas",
            phoneHandles: ["+44 20 7946 0123", "+44 415 555 0102"]
        )
        let resolver = ContactResolver(store: FixtureContactStore(cards: [usCard, foreignCard]))

        // Lookup direction: foreign explicit country code sharing 10-digit suffix with US card must NOT match US card.
        #expect(try resolver.resolveHandle("+1 (415) 555-0101").contact?.id == "c-us")
        #expect(try resolver.resolveHandle("+44 415 555 0101").contact == nil)

        // Index direction: US query sharing 10-digit suffix with foreign card must NOT match foreign card.
        #expect(try resolver.resolveHandle("(415) 555-0102").contact == nil)
        #expect(try resolver.resolveHandle("+14155550102").contact == nil)
        #expect(try resolver.resolveHandle("+44 20 7946 0123").contact?.id == "c-foreign")
    }

    @Test("S-13: ContactCatalog drops hand-rolled NANP area-code table and uses PhoneNumberKit")
    func contactCatalogDropsCustomNANPTable() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let catalog = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/SmithIdentity/ContactCatalog.swift"),
            encoding: .utf8
        )
        #expect(!catalog.contains("usAreaCodes"))
        #expect(!catalog.contains("extractCleanUSNumber"))
        #expect(catalog.contains("PhoneNumberUtility"))
    }
}
