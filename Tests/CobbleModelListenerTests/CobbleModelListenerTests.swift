import CobbleModelListener
import Testing

@Suite("CobbleModelListener target")
struct CobbleModelListenerTargetTests {
    @Test("The Model Listener target builds")
    func targetBuilds() {
        #expect(String(describing: CobbleModelListener.self) == "CobbleModelListener")
    }
}
