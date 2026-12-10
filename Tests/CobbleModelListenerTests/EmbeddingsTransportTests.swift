@testable import CobbleMLRuntime
import Foundation
import SmithCore
import SmithMLContract
import Testing

struct EmbeddingsTransportTests {
    @Test("A cold offline request never joins an in-flight online load")
    func independentColdLoads() async throws {
        let policies = SharedBox<[Bool]>([])
        let service = TextEmbeddingService(lane: .init()) { offline in
            policies.update { $0.append(offline) }
            if offline { throw SmithError(code: "model_not_cached", message: "Fixture cache is empty.") }
            try await Task.sleep(for: .seconds(10))
            return StubEmbeddingBackend(received: .init([]))
        }
        let fixture = try ListenerFixture(service: service)
        defer { fixture.server.stop() }
        let online = Task { try await fixture.client.embed() }
        defer { online.cancel() }
        try await eventually { policies.value == [false] }
        await #expect { try await fixture.client.embed(offline: true) } throws: {
            ($0 as? SmithError)?.code == "model_not_cached"
        }
        #expect(policies.value == [false, true])
    }

    @Test("Admitted compute can outlast three seconds")
    func admittedCompute() async throws {
        let fixture = try ListenerFixture(service: .init { SlowBackend(delay: .milliseconds(3_150)) })
        defer { fixture.server.stop() }
        #expect(try await fixture.client.embed().vectors == [[1]])
    }

    @Test("An admitted deadline cancels the connection and returns a terminal timeout")
    func admittedTimeout() async throws {
        let backend = SlowBackend(delay: .seconds(10))
        let fixture = try ListenerFixture(service: .init { backend }, timeout: .milliseconds(100))
        defer { fixture.server.stop() }
        await #expect { try await fixture.client.embed() } throws: {
            ($0 as? SmithError)?.code == "ml_listener_timeout"
        }
        try await eventually { backend.cancelled.value == 1 }
    }
}
