@testable import SmithIdentity
import Testing

struct ContactResolverUnitTests {
    @Test func phoneNormalizationMatchesPhoneNumberKit() throws {
        let utility = try #require(PhoneNumberMetadataLoader.makeUtility())
        for (region, raw) in [
            ("US", "(202) 555-0101"), ("US", "2025550101"), ("US", "1.202.555.0101"),
            ("US", "+1\u{00A0}(202)\u{00A0}555-0101"), ("US", "1(202)555-0101"), ("US", "+1 (202) 555 0101"),
            ("GB", "+1 202 555 0101"), ("US", "+44 1632 960001"), ("GB", "020 7946 0000"),
            ("GB", "2025550101"), ("US", "911"), ("US", "202-555-0101 ext 9"),
            ("US", "102-555-0101"), ("US", "202-155-0101"), ("US", "*2025550101#"),
            ("US", "555-234-5678"), ("US", "+1 (555) 234-5678"), ("ZZ", "+1 (555) 234-5678"),
            ("US", "+1-999-555-0101"), ("US", "+1-200-555-0101"), ("US", "911-555-0101"),
            ("US", "202---555---0101"), ("US", "202\n555\n0101")
        ] {
            let parsed = try? utility.parse(raw, withRegion: raw.hasPrefix("+") ? "US" : region)
            let expected = parsed.map { utility.format($0, toType: .e164) } ?? raw
            #expect(ContactResolver(defaultRegion: region).normalizeHandle(raw) == expected)
        }
    }

    @Test func targetedEmailMatchesCachedResolution() throws {
        let unique = ContactCard(
            id: "one", displayName: "One", phoneHandles: ["(202) 555-0101"],
            emailHandles: [" Unique@Example.Invalid "], note: "Entitled note"
        )
        let shared = "shared@example.invalid"
        let store = FixtureContactStore(hasNotesEntitlement: true, cards: [
            unique, unique, ContactCard(id: "two", displayName: "Two", emailHandles: [shared]),
            ContactCard(id: "three", displayName: "Three", emailHandles: [shared])
        ])
        let resolver = ContactResolver(store: store)
        let emails = [" UNIQUE@example.invalid ", shared, "missing@example.invalid", "unique@example.invalid"]
        let targeted = try resolver.resolveHandles(emails)
        #expect(targeted.map { $0.contact?.id } == ["one", nil, nil, "one"])
        #expect(targeted.first?.contact?.phoneHandles == ["+12025550101"])
        #expect(targeted.first?.contact?.emailHandles == ["unique@example.invalid"])
        #expect(targeted.first?.contact?.note == "Entitled note")
        #expect(store.enumerateCallCount == 0)
        #expect(store.targetedEmailLookups == [Set(emails.map(ContactHandleNormalizer.emailKey))])
        _ = try resolver.resolveHandle("911")
        #expect(try resolver.resolveHandles(emails) == targeted)
        #expect(store.targetedEmailLookups.count == 1)
        #expect(store.enumerateCallCount == 1)

        // After a change invalidates the cached catalog, an email-only call uses the targeted path again.
        store.updateCards([unique], notify: true)
        let afterInvalidation = try resolver.resolveHandles(["UNIQUE@example.invalid"])
        #expect(afterInvalidation.first?.contact == targeted.first?.contact)
        #expect(store.enumerateCallCount == 1)
        #expect(store.targetedEmailLookups.count == 2)
    }

    @Test func contactStoreEmailMatchingNormalizesAndShortCircuitsEmpty() throws {
        struct DefaultStore: ContactStore {
            let backing: FixtureContactStore
            func authorizationStatus() -> ContactsAccessStatus { backing.authorizationStatus() }
            func hasNotesEntitlement() -> Bool { backing.hasNotesEntitlement() }
            func enumerateAllCards(includeNotes: Bool) throws -> [ContactCard] {
                try backing.enumerateAllCards(includeNotes: includeNotes)
            }
            func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AnyObject? {
                backing.observeChanges(handler)
            }
        }
        let card = ContactCard(id: "one", displayName: "One", emailHandles: ["Alice@Example.Invalid"])
        let fixture = FixtureContactStore(cards: [card])
        #expect(try fixture.cards(matchingEmails: []).isEmpty)
        #expect(fixture.targetedEmailLookups.isEmpty)
        #expect(try fixture.cards(matchingEmails: ["  ALICE@example.invalid "]).map(\.id) == ["one"])

        let fallback = DefaultStore(backing: FixtureContactStore(cards: [card]))
        #expect(try fallback.cards(matchingEmails: []).isEmpty)
        #expect(fallback.backing.enumerateCallCount == 0)
        #expect(try fallback.cards(matchingEmails: ["ALICE@EXAMPLE.INVALID"]).map(\.id) == ["one"])
        #expect(fallback.backing.enumerateCallCount == 1)
    }

    @Test("A Handle shared by distinct Contact Cards leaves passive resolution ambiguous")
    func sharedHandleIsAmbiguous() throws {
        let store = FixtureContactStore(cards: [
            ContactCard(id: "card-1", displayName: "Fixture One", phoneHandles: ["(202) 555-0101"]),
            ContactCard(id: "card-2", displayName: "Fixture Two", phoneHandles: ["+1 202 555 0101"])
        ])

        let result = try ContactResolver(store: store).resolveHandle("+12025550101")

        #expect(result.contactsAccess == .granted)
        #expect(result.normalizedHandle == "+12025550101")
        #expect(result.contact == nil)
    }

    @Test("Batch resolution preserves Handle order and duplicates using a single enumeration")
    func batchPreservesHandleOrder() throws {
        let card = ContactCard(
            id: "card-1",
            displayName: "Fixture One",
            phoneHandles: ["(202) 555-0101"],
            emailHandles: ["  FIXTURE@EXAMPLE.INVALID  "]
        )
        let store = FixtureContactStore(cards: [card])
        let handles = ["  FIXTURE@EXAMPLE.INVALID  ", "   42  ", "+12025550101", "+12025550101"]

        let results = try ContactResolver(store: store).resolveHandles(handles)

        #expect(results.map(\.rawHandle) == handles)
        #expect(results.map(\.normalizedHandle) == ["fixture@example.invalid", "42", "+12025550101", "+12025550101"])
        #expect(results.map { $0.contact?.id } == ["card-1", nil, "card-1", "card-1"])
        #expect(results.first?.contact?.emailHandles == ["fixture@example.invalid"])
        #expect(store.enumerateCallCount == 1)
    }

    @Test("An unmatched name returns contact_not_found with exit 3")
    func unmatchedNameReturnsNotFound() throws {
        let store = FixtureContactStore(cards: [
            ContactCard(id: "card-1", displayName: "Fixture One")
        ])
        let resolver = ContactResolver(store: store)

        do {
            _ = try resolver.resolveByName("Missing fixture")
            Issue.record("Expected contact_not_found")
        } catch let error as SmithError {
            #expect(error.code == "contact_not_found")
            #expect(error.exitCode.rawValue == 3)
        }
    }

    @Test("Organization names match by full name and individual tokens")
    func organizationMatchesByNameAndToken() throws {
        let store = FixtureContactStore(cards: [
            ContactCard(
                id: "card-1",
                displayName: "Fixture One",
                organizationName: "Fixture-Works Collective"
            )
        ])
        let resolver = ContactResolver(store: store)

        let byFullName = try resolver.resolveByName("  FIXTURE-WORKS   collective  ")
        let byToken = try resolver.resolveByName("works")

        #expect(byFullName.id == "card-1")
        #expect(byToken == byFullName)
    }

    @Test("The resolver includes notes when the store has the notes entitlement")
    func entitledStoreIncludesNotes() throws {
        let card = ContactCard(id: "card-1", displayName: "Fixture One", note: "Fixture note")
        let store = FixtureContactStore(hasNotesEntitlement: true, cards: [card])

        let result = try ContactResolver(store: store).resolveByName("Fixture One")

        #expect(store.lastIncludeNotesRequested == true)
        #expect(result.note == "Fixture note")
    }

    @Test("Concurrent first lookups share one catalog enumeration")
    func concurrentLookupsShareCatalog() async throws {
        let store = FixtureContactStore(cards: [
            ContactCard(id: "card-1", displayName: "Fixture One", phoneHandles: ["(202) 555-0101"])
        ])
        let resolver = ContactResolver(store: store)

        try await withThrowingTaskGroup(of: HandleResolution.self) { group in
            for _ in 0..<16 {
                group.addTask { try resolver.resolveHandle("+12025550101") }
            }
            for try await result in group {
                #expect(result.contact?.id == "card-1")
            }
        }
        #expect(store.enumerateCallCount == 1)
    }
}
