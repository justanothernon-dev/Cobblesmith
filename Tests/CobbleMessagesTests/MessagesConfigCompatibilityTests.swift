@testable import CobbleMessages
import Foundation
import SmithCore
import Testing

@Suite("Messages Config Compatibility")
struct MessagesConfigCompatibilityTests {
    private static let registry = DomainRegistry(descriptors: [CobbleMessagesDomain.descriptor])

    private func load(_ json: String, in dir: URL, name: String = "config.json") throws -> SmithConfig {
        let url = dir.appendingPathComponent(name)
        try Data(json.utf8).write(to: url)
        return try SmithConfigLoader.load(from: url, registry: Self.registry)
    }

    private func makeDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-msg-compat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("A messages section carrying retired keys loads its retained keys and ignores the rest")
    func retiredMessagesKeysAreIgnored() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let loaded = try load("""
        {
          "direct": true,
          "writeHostIdleSeconds": 90,
          "messages": {
            "autoMarkRead": false,
            "defaultDryRun": true,
            "writeHostIdleTimeout": "4m",
            "secondaryIdleTimeout": "never",
            "primaryInstance": true
          }
        }
        """, in: dir)

        #expect(loaded.direct)
        #expect(loaded.writeHostIdleSeconds == 90)
        #expect(loaded.messages == CobbleMessagesConfig(autoMarkRead: false, secondaryIdleTimeout: "never"))
        #expect(loaded.messages.resolvedSecondaryIdleSeconds == nil)
        #expect(loaded.resolvedHostIdleSeconds == 90)
    }

    @Test("A missing or partial messages section keeps the documented defaults")
    func missingMessagesSectionKeepsDefaults() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        for json in [
            #"{"writeHostIdleSeconds": 90}"#, #"{"writeHostIdleSeconds": 90, "messages": {}}"#,
            #"{"writeHostIdleSeconds": 90, "messages": null}"#
        ] {
            let loaded = try load(json, in: dir)
            #expect(loaded.messages == CobbleMessagesConfig.default)
            #expect(loaded.messages.autoMarkRead == true)
            #expect(loaded.messages.secondaryIdleTimeout == "2h")
            #expect(loaded.messages.resolvedSecondaryIdleSeconds == 7_200)
            #expect(loaded.resolvedHostIdleSeconds == 90)
        }
    }

    @Test("Only the top-level hostIdleTimeout and writeHostIdleSeconds set the host idle time")
    func hostIdleTimeoutPrecedence() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let overridden = try load("""
        {"hostIdleTimeout": "0s", "writeHostIdleSeconds": 90, "messages": {"writeHostIdleTimeout": "4m"}}
        """, in: dir)
        #expect(overridden.resolvedHostIdleSeconds == 0)

        let retired = try load(#"{"messages": {"writeHostIdleTimeout": "never"}}"#, in: dir)
        #expect(retired.resolvedHostIdleSeconds == SmithConfig.default.writeHostIdleSeconds)
    }

    @Test("Invalid messages durations and value types still fail closed as invalid_config usage errors")
    func invalidMessagesValuesFailClosed() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        for (index, value) in ["forever", "0"].enumerated() {
            let name = "bad-\(index).json"
            let error = #expect(throws: SmithError.self) {
                _ = try load(#"{"messages": {"secondaryIdleTimeout": "\#(value)"}}"#, in: dir, name: name)
            }
            let path = dir.appendingPathComponent(name).path
            #expect(error?.code == "invalid_config")
            #expect(error?.exitCode == .usageError)
            #expect(error?.message == "Invalid messages.secondaryIdleTimeout \"\(value)\" in \(path).")
        }

        for (index, json) in [#"{"messages": {"autoMarkRead": "yes"}}"#, #"{"messages": 5}"#].enumerated() {
            let error = #expect(throws: SmithError.self) {
                _ = try load(json, in: dir, name: "malformed-\(index).json")
            }
            #expect(error?.code == "invalid_config")
            #expect(error?.exitCode == .usageError)
        }
        #expect(try load(#"{"messages": {"writeHostIdleTimeout": "forever-ish"}}"#, in: dir).messages == .default)
    }

    @Test("A config built from a messages section keeps it and leaves host settings at their defaults")
    func builtMessagesConfigStaysScoped() {
        let messages = CobbleMessagesConfig(autoMarkRead: false, secondaryIdleTimeout: "10m")
        let built = SmithConfig(messages: messages)
        #expect(built.messages == messages)
        #expect(built.messages.resolvedSecondaryIdleSeconds == 600)
        #expect(built.resolvedHostIdleSeconds == SmithConfig.default.resolvedHostIdleSeconds)
    }
}
