@testable import CobbleNotes
import CoreGraphics
import Foundation
import SmithCore
import SmithTestSupport
import SmithVision
import Testing

extension NotesSQLiteReadAcceptanceTests {
    // Proves Notes JSON names an unaliased Notes Account by its account name, and --account accepts that name.
    @Test("Unaliased accounts read and select by account name instead of UUID")
    func unaliasedAccountsUseAccountName() throws {
        let dir = try makeTempDir(prefix: "notes-acct-name")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        _ = fixture
        let service = makeService(storeRoot: dir)

        #expect(Set(try service.accounts().results.map(\.account)) == Set(["Work iCloud", "On My Mac"]))
        let byName = try service.list(NotesListQuery(account: "work icloud")).results
        #expect(!byName.isEmpty && byName.allSatisfy { $0.account == "Work iCloud" })
        let byUUID = try service.list(NotesListQuery(account: Self.workAcctUUID)).results
        #expect(byName.map(\.id) == byUUID.map(\.id))
        let item = try #require(try service.get(id: Self.richNoteUUID).results.first)
        #expect(item.account == "Work iCloud")
    }

    // Proves a whitespace-only account name falls back to the account identifier.
    @Test("A blank account name labels the account by its identifier")
    func blankAccountNameFallsBackToIdentifier() throws {
        let dir = try makeTempDir(prefix: "notes-acct-blank")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        try fixture.exec("UPDATE ZICCLOUDSYNCINGOBJECT SET ZNAME = '   ' WHERE Z_PK = 1;")
        let accounts = try makeService(storeRoot: dir).accounts().results
        #expect(accounts.first { $0.accountId == Self.workAcctUUID }?.account == Self.workAcctUUID)
    }

    // Proves a plain list fetches only one row past its page, while a content filter fetches the scan budget.
    @Test("Plain list bounds its row fetch to the page size")
    func plainListBoundsRowFetch() {
        #expect(NotesSearchEngine.rowFetchLimit(NotesListQuery(limit: 25)) == 26)
        #expect(NotesSearchEngine.rowFetchLimit(NotesListQuery(limit: 25, metadataScanLimit: 10)) == 11)
        #expect(NotesSearchEngine.rowFetchLimit(NotesListQuery(query: "venue", limit: 25)) == 2_001)
        #expect(NotesSearchEngine.rowFetchLimit(NotesListQuery(tag: "launch", limit: 25)) == 2_001)
    }
}
