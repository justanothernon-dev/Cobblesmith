import CobbleSemanticIndex
import Testing

@Suite("CobbleSemanticIndex target")
struct CobbleSemanticIndexTargetTests {
    @Test("The Semantic Index target builds")
    func targetBuilds() {
        #expect(String(describing: CobbleSemanticIndex.self) == "CobbleSemanticIndex")
    }
}
