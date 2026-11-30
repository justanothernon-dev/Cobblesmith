import Foundation
import GrannyCore
import Testing

@Suite("Reminders Config Acceptance")
struct RemindersConfigAcceptanceTests {
    @Test("GrannyConfig loads optional reminders scope and fails closed on malformed values")
    func remindersConfigParsingAndFailClosedValidation() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-rem-cfg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let validURL = tempDir.appendingPathComponent("valid.json")
        let validJSON = """
        {
          "reminders": {
            "defaultList": {"title": "Studio Ops", "account": "iCloud"},
            "lists": ["Studio Ops", "Errands"],
            "excludeLists": ["Archive"]
          }
        }
        """
        try Data(validJSON.utf8).write(to: validURL)
        let config = try GrannyConfigLoader.load(from: validURL)
        #expect(config.reminders?.defaultList == GrannyRemindersDefaultTarget(title: "Studio Ops", account: "iCloud"))
        #expect(config.reminders?.lists == ["Studio Ops", "Errands"])
        #expect(config.reminders?.excludeLists == ["Archive"])
        #expect(config.applyingOverrides(direct: true).reminders == config.reminders)

        let badPayloads = [
            #"{"reminders":{"defaultList":""}}"#,
            #"{"reminders":{"defaultList":{"title":"  "}}}"#,
            #"{"reminders":{"defaultList":{"title":"Inbox","account":" "}}}"#,
            #"{"reminders":{"lists":[]}}"#,
            #"{"reminders":{"lists":["   "]}}"#,
            #"{"reminders":{"excludeLists":[""]}}"#
        ]
        for (index, payload) in badPayloads.enumerated() {
            let badURL = tempDir.appendingPathComponent("bad-\(index).json")
            try Data(payload.utf8).write(to: badURL)
            do {
                _ = try GrannyConfigLoader.load(from: badURL)
                Issue.record("Expected invalid_config for payload index \(index)")
            } catch let error as GrannyError {
                #expect(error.code == "invalid_config")
                #expect(error.exitCode == .usageError)
            }
        }
    }
}
