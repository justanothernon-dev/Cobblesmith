import SmithTestSupport
import Testing

@Suite("Screen Slice 1 schemas")
struct ScreenSlice1SchemaTests {
    @Test("S-09 window summary accepts a window and rejects a full-only field")
    func windowDetailsFollowView() async throws {
        let window = #"""
        "appName":"Demo","bundleId":"org.example.demo","displayId":1,
        "frame":{"height":360,"width":640,"x":20,"y":25},
        "onScreen":true,"pid":4402,"title":"Sample invoice","windowId":17
        """#
        let summary = #"{"results":[{"# + window + #"}]}"#
        let full = #"{"results":[{"# + window + #","windowLayer":0}]}"#
        let command = ["screen", "windows"]

        #expect(try await JSONSchemaChecker.violations(response: summary, command: command, view: .summary).isEmpty)
        #expect(try await JSONSchemaChecker.violations(response: full, command: command, view: .summary)
            == ["$.results[0]: undeclared property windowLayer"])
        #expect(try await JSONSchemaChecker.violations(response: full, command: command, view: .full).isEmpty)
    }

    @Test("S-09 capture receipt describes emitted image and extracted text")
    func captureDescribesImageAndDocument() async throws {
        let response = #"""
        {"results":[{"appName":"Demo","bundleId":"org.example.demo","bytes":213,
        "document":{"text":"Sample invoice","paragraphs":["Sample invoice"]},
        "format":"jpeg","heightPx":360,"path":"/tmp/demo.jpg","widthPx":640,"windowId":17}]}
        """#
        #expect(try await JSONSchemaChecker.violations(response: response, command: ["screen", "capture"]).isEmpty)
    }

    @Test("S-09 config schema describes and validates the Screen exclusion list")
    func configDescribesExclusions() async throws {
        let valid = #"{"screen":{"excludeApps":["org.example.demo"]}}"#
        let wrongListType = #"{"screen":{"excludeApps":"org.example.demo"}}"#
        let wrongItemType = #"{"screen":{"excludeApps":[42]}}"#
        let target = ["config"]

        #expect(try await JSONSchemaChecker.violations(response: valid, command: target).isEmpty)
        let badList = try await JSONSchemaChecker.violations(response: wrongListType, command: target)
        #expect(badList.contains { $0.hasPrefix("$.screen.excludeApps: expected array") })
        let badItem = try await JSONSchemaChecker.violations(response: wrongItemType, command: target)
        #expect(badItem.contains { $0.hasPrefix("$.screen.excludeApps[0]: expected string") })
    }
}
