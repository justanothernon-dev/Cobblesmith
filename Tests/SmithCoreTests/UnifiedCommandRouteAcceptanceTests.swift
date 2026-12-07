import Foundation
import Testing

@Suite("Unified Command Route Acceptance")
struct UnifiedCommandRouteAcceptanceTests {
    private var cliDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/cobble", isDirectory: true)
    }

    private func sources() throws -> [(name: String, text: String)] {
        try FileManager.default.contentsOfDirectory(at: cliDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
            .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    }

    @Test("The CLI declares one one-shot command protocol and one streaming protocol, and no per-domain ones")
    func cliDeclaresOnlyTheTwoCommandProtocols() throws {
        let declaration = /(?m)^\s*(?:private |fileprivate )?protocol\s+(\w+)/
        let declared = try sources().flatMap { $0.text.matches(of: declaration).map { String($0.1) } }.sorted()
        #expect(declared == ["CobbleCommand", "CobbleStreamingCommand"])
    }

    @Test("No command picks between a host service and a fresh one by hand")
    func noManualHostOrFreshServiceSelection() throws {
        for (name, text) in try sources() {
            #expect(!text.contains("host?.services"), "Manual host service lookup in \(name)")
            #expect(!text.contains("host.services"), "Manual host service lookup in \(name)")
            #expect(!text.contains("WarmHostServices"), "Hard-coded host services in \(name)")
            #expect(!text.contains("oneShotHandler: {"), "Per-domain one-shot handler in \(name)")
        }
    }

    @Test("The Permission Host parses a one-shot request once and Cobble.swift names no Messages route")
    func hostParsesOnceAndRootNamesNoMessagesRoute() throws {
        let all = try sources()
        let parses = all.filter { $0.text.contains("parseAsRoot(request.arguments)") }
        #expect(parses.map(\.name).sorted() == ["MessagesWatchCommand.swift", "WarmHostRouter.swift"])
        for (name, text) in parses {
            let occurrences = text.components(separatedBy: "parseAsRoot(request.arguments)").count - 1
            #expect(occurrences == 1, "Double parse in \(name)")
        }

        let root = try #require(all.first { $0.name == "Cobble.swift" }).text
        for name in ["MessagesHostWiring", "HostedMessages", "MailReadCommand", "MailBodyIndexCommand"] {
            #expect(!root.contains(name), "Cobble.swift still names \(name)")
        }
        #expect(!all.contains { $0.name == "MessagesHostWiring.swift" })
    }

    @Test("Every registered warm domain builds its service through makeWarmService")
    func warmDomainsUseMakeWarmService() throws {
        let root = cliDir.deletingLastPathComponent()
        for file in [
            "CobbleCalendar/CalendarDomainDescriptor.swift", "CobbleReminders/RemindersDomainDescriptor.swift",
            "CobbleMessages/MessagesDomainDescriptor.swift", "CobbleScreen/ScreenDomainDescriptor.swift"
        ] {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            #expect(text.contains("makeWarmService:"), "\(file) builds no warm service")
        }
    }
}
