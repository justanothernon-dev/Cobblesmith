@testable import CobbleMLRuntime
import Foundation
import SmithCore
import SmithMLContract
import Testing

struct ClassifyTransportTests {
    @Test("Warm classification keeps order and local image failures inline")
    func classifyBatch() async throws {
        let fixture = try ListenerFixture()
        defer { fixture.server.stop() }
        let options = try ClassifyOptionSet.parse(nil, kind: .noul)
        let lines = [
            ClassifyBatchLine(id: "first", item: .success(.init(options: options, text: "item"))),
            ClassifyBatchLine(id: "second", item: .success(.init(options: options, imagePath: "/dev/null")))
        ]
        let results = try await fixture.client.classify(lines, relativeTo: "/", offline: true)
        #expect(results.map(\.id) == ["first", "second"])
        #expect(results.first?.winner == "no")
        #expect(results.last?.error?.code == "image_unreadable")
    }

    @Test("Rejects out-of-range image indices and oversized text, image count and byte payloads")
    func limits() async throws {
        let fixture = try ListenerFixture()
        defer { fixture.server.stop() }
        let item = ListenerClassifyItemRequest(id: nil, kind: .noul, optionKeys: ["no", "yes"],
                                              optionDescriptions: nil, question: nil, text: "item", imageIndex: 0)
        for (items, images) in [
            ([item], [Data]()), (Array(repeating: item, count: 501), [Data()]),
            ([item], Array(repeating: Data(), count: 17)),
            ([item], [Data(count: ModelListenerXPC.maxClassifyBatchBytes + 1)])
        ] {
            let input = ListenerClassifyRequest(items: items, offline: true)
            await #expect {
                try await fixture.client.request(.classify, input, images: images, as: [ClassifyBatchResultItem].self)
            } throws: { ($0 as? SmithError)?.code == "invalid_listener_message" }
        }
    }
}
