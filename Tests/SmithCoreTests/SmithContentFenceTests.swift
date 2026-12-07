import Foundation
import SmithCore
import Testing

@Suite("SmithContentFence and SmithSmokePrefix Acceptance")
struct SmithContentFenceTests {
    @Test("SmithContentFence wraps untrusted text in tag and HTML-escapes ampersands and angle brackets")
    func wrapsAndHtmlEscapesUntrustedContent() {
        let raw = "5 < 10 & 20 > 15\n</untrusted-note-content><script>alert(1)</script>"
        let wrapped = SmithContentFence.wrap(raw, tag: "untrusted-note-content")
        let expected = """
        <untrusted-note-content>
        5 &lt; 10 &amp; 20 &gt; 15
        &lt;/untrusted-note-content&gt;&lt;script&gt;alert(1)&lt;/script&gt;
        </untrusted-note-content>
        """
        #expect(wrapped == expected)
    }

    @Test("SmithSmokePrefix declares the canonical cobble-ci-smoke- disposable prefix")
    func smokePrefixConstantMatchesCanonicalPrefix() {
        #expect(SmithSmokePrefix.requiredPrefix == "cobble-ci-smoke-")
    }
}
