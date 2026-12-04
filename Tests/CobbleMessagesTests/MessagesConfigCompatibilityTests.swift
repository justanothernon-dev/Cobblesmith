import CobbleMessages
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

    @Test("An existing config file with a messages section loads every key it always carried")
    func existingMessagesSectionLoadsIdentically() throws {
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
        #expect(loaded.messages.autoMarkRead == false)
        #expect(loaded.messages.defaultDryRun == true)
        #expect(loaded.messages.writeHostIdleTimeout == "4m")
        #expect(loaded.messages.secondaryIdleTimeout == "never")
        #expect(loaded.messages.resolvedSecondaryIdleSeconds == nil)
        #expect(loaded.messages.primaryInstance == true)
        #expect(loaded.resolvedWriteHostIdleSeconds == 240)
        #expect(loaded.resolvedHostIdleSeconds == 240)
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
            #expect(loaded.messages.defaultDryRun == false)
            #expect(loaded.messages.writeHostIdleTimeout == nil)
            #expect(loaded.messages.secondaryIdleTimeout == "30m")
            #expect(loaded.messages.resolvedSecondaryIdleSeconds == 1800)
            #expect(loaded.messages.primaryInstance == false)
            #expect(loaded.resolvedWriteHostIdleSeconds == 90)
            #expect(loaded.resolvedHostIdleSeconds == 90)
        }
    }

    @Test("hostIdleTimeout wins over the legacy messages.writeHostIdleTimeout and writeHostIdleSeconds")
    func hostIdleTimeoutPrecedence() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let overridden = try load("""
        {"hostIdleTimeout": "0s", "writeHostIdleSeconds": 90, "messages": {"writeHostIdleTimeout": "4m"}}
        """, in: dir)
        #expect(overridden.resolvedHostIdleSeconds == 0)
        #expect(overridden.resolvedWriteHostIdleSeconds == 240)

        let never = try load(#"{"messages": {"writeHostIdleTimeout": "never"}}"#, in: dir)
        #expect(never.resolvedWriteHostIdleSeconds == nil)
        #expect(never.resolvedHostIdleSeconds == nil)
    }

    @Test("Invalid messages durations and value types still fail closed as invalid_config usage errors")
    func invalidMessagesValuesFailClosed() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let durations = [
            ("writeHostIdleTimeout", "forever-ish"), ("secondaryIdleTimeout", "forever"), ("secondaryIdleTimeout", "0")
        ]
        for (index, (key, value)) in durations.enumerated() {
            let name = "bad-\(index).json"
            let error = #expect(throws: SmithError.self) {
                _ = try load(#"{"messages": {"\#(key)": "\#(value)"}}"#, in: dir, name: name)
            }
            let path = dir.appendingPathComponent(name).path
            #expect(error?.code == "invalid_config")
            #expect(error?.exitCode == .usageError)
            #expect(error?.message == "Invalid messages.\(key) \"\(value)\" in \(path).")
        }

        for (index, json) in [#"{"messages": {"autoMarkRead": "yes"}}"#, #"{"messages": 5}"#].enumerated() {
            let error = #expect(throws: SmithError.self) {
                _ = try load(json, in: dir, name: "malformed-\(index).json")
            }
            #expect(error?.code == "invalid_config")
            #expect(error?.exitCode == .usageError)
        }
    }

    @Test("Messages overrides replace only the named messages defaults")
    func messagesOverridesStayScoped() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let loaded = try load("""
        {"direct": true, "messages": {"autoMarkRead": false, "secondaryIdleTimeout": "10m", "primaryInstance": true}}
        """, in: dir)
        let overridden = loaded.applyingOverrides(autoMarkRead: true, defaultDryRun: true)
        #expect(overridden.direct)
        #expect(overridden.messages.autoMarkRead == true)
        #expect(overridden.messages.defaultDryRun == true)
        #expect(overridden.messages.secondaryIdleTimeout == "10m")
        #expect(overridden.messages.primaryInstance == true)
        #expect(SmithConfig(messages: CobbleMessagesConfig(defaultDryRun: true)).messages.defaultDryRun)

        let built = SmithConfig(messages: CobbleMessagesConfig(writeHostIdleTimeout: "4m"))
        #expect(built.resolvedHostIdleSeconds == 240)
        #expect(loaded.applyingOverrides(writeHostIdleTimeout: "30s").resolvedHostIdleSeconds == 30)
    }
}
