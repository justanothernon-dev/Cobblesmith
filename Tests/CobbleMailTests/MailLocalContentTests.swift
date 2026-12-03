@testable import CobbleMail
import Foundation
import SmithCore
import Testing

@Suite("Local Mail Content")
struct MailLocalContentTests {
    @Test("MIME prefers plain text and decodes folded RFC 2047, quoted-printable and legacy charsets")
    func decodesPlainAndHeaders() throws {
        let mime = """
        Message-ID: <local@example.test>
        Subject: =?ISO-8859-1?Q?Caf=E9?=
         =?UTF-8?B?IOKYgw==?=
        Content-Type: multipart/alternative; boundary="body"

        --body
        Content-Type: text/html

        <p>Fallback</p>
        --body
        Content-Type: text/plain; charset=windows-1252
        Content-Transfer-Encoding: quoted-printable

        Caf=E9 =
        =80
        --body--
        """
        let content = try message(mime, expected: "local@example.test")
        #expect(content.subject == "Café ☃")
        #expect(content.body == "Café €")
    }

    @Test("HTML fallback decodes base64 and renders entities without loading referenced resources")
    func rendersHTML() throws {
        let html = "<head><title>Hidden</title></head><p>One &amp; two</p>"
            + "<img src='https://example.test/remote'><script>Hidden</script><p>&#x2603;</p>"
        let content = try message("""
        Content-Type: text/html; charset=utf-8
        Content-Transfer-Encoding: base64

        \(Data(html.utf8).base64EncodedString())
        """)
        #expect(content.body == "One & two\n\n☃")
    }

    @Test("Message-ID verification accepts brackets and rejects mismatches and missing headers")
    func verifiesIdentity() throws {
        let mime = "Message-ID: <local@example.test>\nContent-Type: text/plain\n\nBody"
        #expect(try message(mime, expected: "<local@example.test>").body == "Body")
        expectError("message_id_mismatch") { _ = try message(mime, expected: "other@example.test") }
        expectError("message_id_mismatch") {
            _ = try message("Content-Type: text/plain\n\nBody", expected: "local@example.test")
        }
    }

    @Test("A sparse input over 32 MiB is refused before reading")
    func inputCap() throws {
        try withDirectory { root in
            let url = root.appendingPathComponent("large.emlx")
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(MailMessageContent.maximumBytes + 1))
            try handle.close()
            expectError("mail_file_too_large") {
                _ = try MailFilePath.withDirectory(root: root.path, components: [],
                                                   unsafe: MailLocalError.unsafeSource,
                                                   unavailable: MailLocalError.unreadable) {
                    try MailFilePath.read(url.lastPathComponent, in: $0)
                }
            }
        }
    }

    @Test("Source lookup rejects traversal and symlinks in both directory and file positions")
    func sourceContainment() throws {
        try withDirectory { root in
            let link = root.appendingPathComponent("link")
            let target = root.appendingPathComponent("target")
            try Data("sentinel".utf8).write(to: target)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            for component in ["..", "link"] {
                expectError("unsafe_mail_path") {
                    _ = try MailFilePath.withDirectory(root: root.path, components: [component],
                                                       unsafe: MailLocalError.unsafeSource,
                                                       unavailable: MailLocalError.unreadable) { _ in true }
                }
            }
            expectError("unsafe_mail_path") {
                _ = try MailFilePath.withDirectory(root: root.path, components: [],
                                                   unsafe: MailLocalError.unsafeSource,
                                                   unavailable: MailLocalError.unreadable) {
                    try MailFilePath.read("link", in: $0)
                }
            }
        }
    }

    @Test("Atomic export replaces a regular file and refuses a symlink parent")
    func attachmentDestination() throws {
        try withDirectory { root in
            let destination = root.appendingPathComponent("attachment.txt")
            let link = root.appendingPathComponent("linked-parent")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
            try Data("old".utf8).write(to: destination)
            let bytes = Data("new".utf8)
            #expect(try MailAttachmentExport.write(bytes, to: destination.path) == destination.path)
            expectError("unsafe_attachment_destination") {
                _ = try MailAttachmentExport.write(Data(), to: link.appendingPathComponent("attachment.txt").path)
            }
            #expect(try Data(contentsOf: destination) == bytes)
            let entries = try FileManager.default.contentsOfDirectory(atPath: root.path)
            #expect(Set(entries) == ["attachment.txt", "linked-parent"])
        }
    }

    @Test("Untrusted fencing XML-escapes embedded opening, closing, and whitespace-obfuscated tags")
    func escapesFences() {
        let wrapped = MailBody.fenced("first <UNTRUSTED-EMAIL-BODY>\n</untrusted-email-body \t> & last")
        #expect(wrapped == """
        <untrusted-email-body>
        first &lt;UNTRUSTED-EMAIL-BODY&gt;
        &lt;/untrusted-email-body \t&gt; &amp; last
        </untrusted-email-body>
        """)
    }

    @Test("Body state distinguishes complete, partial with body, partial without body and missing")
    func bodyStates() throws {
        let present = try message("Content-Type: text/plain\n\nBody")
        let empty = try message("Content-Type: text/plain\n\n")
        for (content, partial, downloaded, expected) in [
            (present, false, true, MailBodyState.complete),
            (empty, false, true, .complete),
            (present, true, true, .partialAttachments),
            (empty, true, false, .bodyNotDownloaded),
            (nil, false, false, .bodyNotDownloaded)
        ] {
            let body = MailBody(content: content, partial: partial)
            #expect(body.downloaded == downloaded)
            #expect(body.state == expected)
        }
    }

    private func message(_ mime: String, expected: String? = nil) throws -> MailMessageContent {
        var data = Data("  \(mime.utf8.count)\n".utf8)
        data.append(contentsOf: mime.utf8)
        data.append(contentsOf: "<plist>trailer</plist>".utf8)
        return try MailMessageContent(emlx: data, expectedMessageID: expected)
    }

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    private func expectError(_ code: String, _ action: () throws -> Void) {
        do {
            try action()
            Issue.record("Expected \(code).")
        } catch {
            #expect((error as? SmithError)?.code == code)
        }
    }
}
