import SmithCore
import Testing

@Suite("SmithCore Content Fence Acceptance (S-07)")
struct MapsSlice2SharedHelpersAcceptanceTests {
    @Test("S-07: SmithContentFence escapes &, <, > and wraps with the requested tag")
    func escapesHTMLMetacharactersAndWrapsWithTag() {
        let fencedAlert = SmithContentFence.wrap(
            "A & C trains delayed <script>alert(1)</script>",
            tag: "untrusted-transit-alert"
        )
        #expect(
            fencedAlert
                == "<untrusted-transit-alert>\nA &amp; C trains delayed &lt;script&gt;alert(1)&lt;/script&gt;\n"
                + "</untrusted-transit-alert>"
        )

        let fencedMail = SmithContentFence.wrap("Hello <world> & friends", tag: "untrusted-email-body")
        #expect(
            fencedMail
                == "<untrusted-email-body>\nHello &lt;world&gt; &amp; friends\n</untrusted-email-body>"
        )
    }
}
