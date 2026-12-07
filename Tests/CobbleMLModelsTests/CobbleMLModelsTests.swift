import CobbleMLModels
import Testing

@Suite("CobbleMLModels target")
struct CobbleMLModelsTargetTests {
    @Test("The Core ML models target builds")
    func targetBuilds() {
        #expect(String(describing: CobbleMLModels.self) == "CobbleMLModels")
    }
}
