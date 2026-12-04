import SmithTestSupport
import SmithCore
import SmithIdentity
import Testing
@testable import CobbleMail

struct MailContactResolutionTests {
    let card = ContactCard(id: "fixture", displayName: "Example Team",
                           emailHandles: ["desk@example.test", "team@example.test"])

    @Test func expandsNameToEmailHandlesAndResolvesReturnedParticipants() throws {
        let contacts = MailContacts(resolver: ContactResolver(store: FixtureContactStore(cards: [card])))
        #expect(Set(try contacts.searchHandles("Example Team")) == Set(card.emailHandles))
        let names = try contacts.displayNames(["desk@example.test", "unknown@example.test"])
        #expect(names == ["desk@example.test": "Example Team"])
    }

    @Test func ambiguousNameFailsWithoutGuessing() {
        let second = ContactCard(id: "second", displayName: "Example Team", emailHandles: ["other@example.test"])
        let contacts = MailContacts(resolver: ContactResolver(store: FixtureContactStore(cards: [card, second])))
        #expect(throws: SmithError.self) { try contacts.searchHandles("Example Team") }
    }

    @Test func rawEmailWorksWithoutContactsPermission() throws {
        let store = FixtureContactStore(status: .denied)
        let contacts = MailContacts(resolver: ContactResolver(store: store))
        #expect(try contacts.searchHandles("DESK@example.test") == ["desk@example.test"])
        #expect(try contacts.displayNames(["desk@example.test"]).isEmpty)
        #expect(store.enumerateCallCount == 0)
    }
}
