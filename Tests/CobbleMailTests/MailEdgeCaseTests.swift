@testable import CobbleMail
import Foundation
import SmithCore
import SmithIdentity
import Testing

@Suite("CobbleMail Adversarial Review Regression Fixes")
struct MailReviewFixesUnitTests {
    @Test("Attachment export refuses Cobblesmith config, scopes, and Containers destinations")
    func attachmentExportBlocksHostPolicyAndAppleContainers() {
        let home = SmithPaths.homeDirectoryURL()
        let blocked = [
            home.appendingPathComponent(".config/cobble/scopes.json").path,
            home.appendingPathComponent(".config/cobble/config.json").path,
            home.appendingPathComponent(".local/state/cobble/permission-host.json").path,
            home.appendingPathComponent("Library/Containers/com.apple.Safari/Data/file.txt").path,
            home.appendingPathComponent("Library/Application Support/Cobblesmith/mail/body-index.sqlite").path
        ]
        for path in blocked {
            do {
                _ = try MailAttachmentExport.write(Data("blocked".utf8), to: path)
                Issue.record("Expected unsafe_attachment_destination for \(path)")
            } catch let error as SmithError {
                #expect(error.code == "unsafe_attachment_destination")
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    @Test("Ambiguous Contact Resolution hides unrelated Contact Card candidates from Mail callers")
    func ambiguousContactOmitsCandidateCards() {
        let cards = [
            ContactCard(id: "c1", displayName: "Alex Rivera", phoneHandles: ["+15550001111"],
                        emailHandles: ["alex1@example.test"]),
            ContactCard(id: "c2", displayName: "Alex Rivera", phoneHandles: ["+15550002222"],
                        emailHandles: ["alex2@example.test"])
        ]
        let contacts = MailContacts(resolver: ContactResolver(store: FixtureContactStore(cards: cards)))
        do {
            _ = try contacts.searchHandles("Alex Rivera")
            Issue.record("Expected ambiguity error")
        } catch let error as SmithError {
            #expect(error.code == "ambiguous_contact")
            #expect(error.candidates == nil)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Mixed argv search keeps separate subject and body keywords distinct")
    func mixedArgvPreservesTokenBoundaries() throws {
        let query = try MailSearchQuery(arguments: ["subject:Invoice", "refund"])
        #expect(query.filters == [.subject("Invoice")])
        #expect(query.terms == [.prefix("refund")])

        let accountMixed = try MailSearchQuery(arguments: ["account:work", "quantumledger"])
        #expect(accountMixed.accounts == ["work"])
        #expect(accountMixed.terms == [.prefix("quantumledger")])
    }

    @Test("RFC 2231 extended and continued filenames decode cleanly on inline parts")
    func rfc2231FilenamesDecode() throws {
        let mime = """
        Content-Type: multipart/mixed; boundary="b1"

        --b1
        Content-Type: text/plain

        Hello
        --b1
        Content-Type: application/pdf
        Content-Disposition: attachment; filename*=UTF-8''Caf%C3%A9%20Report.pdf
        Content-Transfer-Encoding: base64

        UERG
        --b1
        Content-Type: text/plain
        Content-Disposition: attachment; filename*0="part-"; filename*1="two.txt"

        data
        --b1--
        """
        let data = Data("\(mime.utf8.count)\n\(mime)<plist></plist>".utf8)
        let content = try MailMessageContent(emlx: data, expectedMessageID: nil)
        #expect(content.attachments.map(\.name) == ["Café Report.pdf", "part-two.txt"])
    }

    @Test("Three-word phrase check rejects disjoint bigrams and matches contiguous phrase")
    func threeWordPhraseExactVerification() {
        let disjoint = "alpha beta unrelated beta gamma"
        let contiguous = "prefix alpha beta gamma suffix"
        let term = MailBodyTerm.phrase(["alpha", "beta", "gamma"])
        #expect(!MailBodyTokens.matches(term, in: disjoint))
        #expect(MailBodyTokens.matches(term, in: contiguous))
    }

    @Test("Scoped body index rebuild preserves other Mail Accounts and scopes status counters")
    func scopedIndexRebuildPreservesOtherAccount() throws {
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-idx-part-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("mail/body-index.sqlite")
        let key: MailBodyIndexKey.Provider = { _ in MailBodyIndexKey(hex: "00112233445566778899aabbccddeeff") }
        let index = MailBodyIndex(url: url, key: key)

        try index.update(storeVersion: "V10", storeIdentity: "V10:uuid-a") { writer in
            try writer.write(MailBodyIndexBatch(
                documents: [
                    writer.tokens.document(rowID: 1, accountID: "personal", text: "velvetlantern"),
                    writer.tokens.document(rowID: 2, accountID: "work", text: "quantumledger")
                ],
                missing: [10: "personal", 20: "work"],
                watermarks: ["personal": 10, "work": 20]
            ))
        }
        #expect(index.status(accountIDs: ["personal"]) == MailBodyIndexStatus(
            present: true, storeVersion: "V10", watermarkRowId: 10, pendingCount: 1
        ))
        #expect(index.status(accountIDs: ["work"]) == MailBodyIndexStatus(
            present: true, storeVersion: "V10", watermarkRowId: 20, pendingCount: 1
        ))

        try index.update(storeVersion: "V10", storeIdentity: "V10:uuid-a") { writer in
            try writer.clearAccounts(["work"])
            try writer.write(MailBodyIndexBatch(
                documents: [writer.tokens.document(rowID: 2, accountID: "work", text: "quantumledger")],
                watermarks: ["work": 2]
            ))
        }
        #expect(try index.candidates(
            [.word("velvetlantern")], storeVersion: "V10", storeIdentity: "V10:uuid-a", accountIDs: ["personal"]
        ) == [1])
        #expect(try index.candidates(
            [.word("velvetlantern")], storeVersion: "V10", storeIdentity: "V10:uuid-a", accountIDs: ["work"]
        ).isEmpty)

        // Same V10 store version with a new Envelope Index UUID invalidates stale postings.
        #expect(throws: SmithError.self) {
            _ = try index.candidates(
                [.word("velvetlantern")], storeVersion: "V10", storeIdentity: "V10:uuid-b", accountIDs: ["personal"]
            )
        }
    }
}
