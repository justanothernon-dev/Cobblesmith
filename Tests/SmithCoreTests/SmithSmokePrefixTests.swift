import SmithCore
import Testing

@Suite("Smith smoke prefix")
struct SmithSmokePrefixTests {
    // Proves the disposable CI smoke prefix matches the canonical prefix shared across live smoke tests.
    @Test("SmithSmokePrefix matches the canonical CI smoke prefix")
    func smokePrefixConstantMatchesCanonicalPrefix() {
        #expect(SmithSmokePrefix.requiredPrefix == "cobble-ci-smoke-")
    }
}
