import SmithTestSupport
import Foundation
import SmithIdentity
import Testing

@Suite("ContactResolver Acceptance")
struct ContactResolverAcceptanceTests {
    @Test("Initialization is lazy and first lookup enumerates ContactStore in a single pass")
    func lazySinglePassEnumerationAndEntitlementCheck() throws {
        let cards = [
            ContactCard(
                id: "card-alex",
                displayName: "Alex Rivera",
                givenName: "Alex",
                familyName: "Rivera",
                nickname: "Lex",
                phoneHandles: ["(415) 555-2671"],
                emailHandles: ["Alex.Rivera@Example.com"],
                note: "Invented private note"
            ),
            ContactCard(
                id: "card-sam",
                displayName: "Sam Taylor",
                givenName: "Sam",
                familyName: "Taylor",
                phoneHandles: ["+44 20 7946 0958"],
                emailHandles: ["sam@example.org"]
            )
        ]

        let store = FixtureContactStore(status: .granted, hasNotesEntitlement: false, cards: cards)
        let resolver = ContactResolver(store: store, defaultRegion: "US")

        #expect(store.enumerateCallCount == 0)

        let first = try resolver.resolveHandle("+14155552671")
        #expect(store.enumerateCallCount == 1)
        #expect(store.lastIncludeNotesRequested == false)
        #expect(first.contactsAccess == .granted)
        #expect(first.contact?.id == "card-alex")
        #expect(first.contact?.displayName == "Alex Rivera")
        #expect(first.contact?.note == nil)

        let second = try resolver.resolveHandle("alex.rivera@example.com")
        #expect(store.enumerateCallCount == 1)
        #expect(second.contact?.id == "card-alex")

        let third = try resolver.resolveHandle("+442079460958")
        #expect(store.enumerateCallCount == 1)
        #expect(third.contact?.id == "card-sam")
    }

    @Test("Handle normalization matches E.164, last-10-digit regionless numbers, and case-insensitive emails")
    func handleNormalizationCoversE164Last10AndEmail() throws {
        let store = FixtureContactStore(
            status: .granted,
            cards: [
                ContactCard(
                    id: "card-jordan",
                    displayName: "Jordan Patel",
                    givenName: "Jordan",
                    familyName: "Patel",
                    phoneHandles: ["555-234-5678"],
                    emailHandles: ["Jordan.Patel@Example.net"]
                )
            ]
        )
        let resolver = ContactResolver(store: store, defaultRegion: "ZZ")

        let byLastTen = try resolver.resolveHandle("+1 (555) 234-5678")
        #expect(byLastTen.contact?.id == "card-jordan")

        let byEmail = try resolver.resolveHandle("JORDAN.PATEL@example.net")
        #expect(byEmail.contact?.id == "card-jordan")
    }

    @Test("Store change notification invalidates cached catalog for subsequent lookups")
    func storeChangeInvalidatesCachedCatalog() throws {
        let store = FixtureContactStore(
            status: .granted,
            cards: [
                ContactCard(
                    id: "card-1",
                    displayName: "Riley Chen",
                    givenName: "Riley",
                    familyName: "Chen",
                    phoneHandles: ["+14155552671"]
                )
            ]
        )
        let resolver = ContactResolver(store: store)

        let initial = try resolver.resolveHandle("+14155552671")
        #expect(initial.contact?.displayName == "Riley Chen")
        #expect(store.enumerateCallCount == 1)

        store.updateCards([
            ContactCard(
                id: "card-1",
                displayName: "Riley Chen-Updated",
                givenName: "Riley",
                familyName: "Chen-Updated",
                phoneHandles: ["+14155552671"]
            ),
            ContactCard(
                id: "card-2",
                displayName: "Morgan Brooks",
                givenName: "Morgan",
                familyName: "Brooks",
                phoneHandles: ["+14155552672"]
            )
        ])

        let updated = try resolver.resolveHandle("+14155552672")
        #expect(store.enumerateCallCount == 2)
        #expect(updated.contact?.displayName == "Morgan Brooks")
    }

    @Test("Missing Contacts access degrades passive reads without prompting and fails name queries with exit 4")
    func missingPermissionDegradesHandleReadsAndFailsNameQueries() throws {
        for missingStatus: ContactsAccessStatus in [.notDetermined, .denied, .restricted] {
            let store = FixtureContactStore(
                status: missingStatus,
                cards: [
                    ContactCard(
                        id: "card-hidden",
                        displayName: "Hidden Person",
                        phoneHandles: ["+14155552671"]
                    )
                ]
            )
            let resolver = ContactResolver(store: store)

            let passive = try resolver.resolveHandle("+14155552671")
            #expect(store.enumerateCallCount == 0)
            #expect(passive.contact == nil)
            #expect(passive.contactsAccess == missingStatus)
            #expect(passive.displayNameOrHandle == "+14155552671")

            do {
                _ = try resolver.resolveByName("Hidden")
                Issue.record("Expected resolveByName to fail when Contacts status is \(missingStatus.rawValue)")
            } catch let error as SmithError {
                #expect(error.exitCode == .permissionOrGuardBlocked)
                #expect(error.missingPermission == "contacts")
                #expect(error.status == missingStatus.rawValue)
            }
        }
    }

    @Test("Name and nickname lookup returns unique match or fails with exit 10 and candidates on ambiguity")
    func nameAndNicknameResolutionHandlesUniqueAndAmbiguousMatches() throws {
        let store = FixtureContactStore(
            status: .granted,
            cards: [
                ContactCard(
                    id: "card-chris-1",
                    displayName: "Chris Alvarez",
                    givenName: "Chris",
                    familyName: "Alvarez",
                    nickname: "Cal",
                    phoneHandles: ["(415) 555-2671"],
                    emailHandles: ["Chris.A@Example.com"]
                ),
                ContactCard(
                    id: "card-chris-2",
                    displayName: "Chris Bennett",
                    givenName: "Chris",
                    familyName: "Bennett",
                    phoneHandles: ["+1 415 555 2672"]
                )
            ]
        )
        let resolver = ContactResolver(store: store, defaultRegion: "US")

        let nicknameMatch = try resolver.resolveByName("cal")
        #expect(nicknameMatch.id == "card-chris-1")
        #expect(nicknameMatch.phoneHandles == ["+14155552671"])
        #expect(nicknameMatch.emailHandles == ["chris.a@example.com"])

        do {
            _ = try resolver.resolveByName("Chris")
            Issue.record("Expected ambiguous_target error when multiple Contact Cards match")
        } catch let error as SmithError {
            #expect(error.exitCode == .ambiguousTarget)
            #expect(error.code == "ambiguous_target")
            #expect(error.candidates?.count == 2)
            let ids = error.candidates?.map(\.id) ?? []
            #expect(ids.contains("card-chris-1"))
            #expect(ids.contains("card-chris-2"))
        }
    }
}
