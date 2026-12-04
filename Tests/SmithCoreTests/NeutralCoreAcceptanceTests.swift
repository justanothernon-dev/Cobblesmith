import Foundation
import SmithCore
import Synchronization
import Testing

@Suite("Neutral SmithCore Acceptance")
struct NeutralCoreAcceptanceTests {
    private var coreDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/SmithCore", isDirectory: true)
    }

    private func source(_ name: String) throws -> String {
        try String(contentsOf: coreDir.appendingPathComponent(name), encoding: .utf8)
    }

    @Test("SmithCore declares no domain-specific config or diagnostic types")
    func smithCoreDeclaresNoDomainConfigOrDiagnosticTypes() throws {
        let files = try FileManager.default.contentsOfDirectory(at: coreDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        let declaration = /\b(?:struct|enum|class|actor|protocol|typealias)\s+(\w+)/
        let domains = ["Messages", "Calendar", "Contacts", "Photos", "Reminders", "Mail", "Memos"]
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let name = file.lastPathComponent
            for match in text.matches(of: declaration) {
                let type = String(match.1)
                #expect(!type.hasPrefix("Cobble"), "Domain type \(type) declared in \(name)")
                let namesDomain = domains.contains { type.contains($0) }
                let isSetting = type.contains("Config") || type.contains("Diagnostic") || type.contains("Weekday")
                #expect(!(namesDomain && isSetting), "Domain type \(type) declared in \(name)")
            }
            #expect(!text.contains("orphanedMessages"), "Messages orphan reporting left in \(name)")
        }
    }

    @Test("SmithConfig, the descriptor contract and the wire protocol name no domain")
    func configDescriptorAndWireNameNoDomain() throws {
        let config = try source("SmithConfig.swift").lowercased()
        for word in ["messages", "calendar", "reminders", "contacts", "photos", "mail"] {
            #expect(!config.contains(word), "SmithConfig.swift still names \(word)")
        }
        #expect(try source("SmithConfig.swift").split(separator: "\n", omittingEmptySubsequences: false).count < 300)
        #expect(!(try source("DomainDescriptor.swift")).contains("oneShotHandler"))
        #expect(!(try source("PermissionHostWireProtocol.swift")).contains("\"messages\""))
    }

    @Test("A domain's legacy idle timeout feeds the host idle time only when hostIdleTimeout is unset")
    func domainSuppliedHostIdleTimeout() throws {
        let registry = DomainRegistry(descriptors: [
            DomainDescriptor(id: "mock_notes", hostIdleTimeout: { data in
                (try? JSONDecoder().decode([String: String].self, from: data))?["idle"]
            })
        ])
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-neutral-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func load(_ json: String) throws -> SmithConfig {
            let url = dir.appendingPathComponent("\(UUID().uuidString).json")
            try Data(json.utf8).write(to: url)
            return try SmithConfigLoader.load(from: url, registry: registry)
        }

        #expect(try load(#"{"writeHostIdleSeconds": 90}"#).resolvedHostIdleSeconds == 90)
        #expect(try load(#"{"writeHostIdleSeconds": 90, "mock_notes": {"idle": "4m"}}"#)
            .resolvedHostIdleSeconds == 240)
        #expect(try load(#"{"hostIdleTimeout": "5s", "mock_notes": {"idle": "4m"}}"#).resolvedHostIdleSeconds == 5)
        #expect(try load(#"{"mock_notes": {"idle": "never"}}"#).resolvedHostIdleSeconds == nil)
        #expect(try load(#"{"mock_notes": {"other": "x"}}"#).domainConfigs["mock_notes"] != nil)
    }

    @Test("A warm service is built from the host context and reaches the shared services it was handed")
    func warmServiceReceivesSharedHostServices() {
        let descriptor = DomainDescriptor(id: "mock_notes", makeWarmService: { context in
            context.shared(String.self) ?? "missing"
        })
        let context = WarmHostServiceContext(sharedServices: ["hello"])
        #expect(descriptor.makeWarmService?(context) as? String == "hello")
        #expect(context.shared(Int.self) == nil)
        #expect(WarmHostServiceContext().shared(String.self) == nil)
    }

    @Test("Lifecycle and stream hooks receive the domain's own warm service")
    func hostHooksReceiveTheWarmService() async throws {
        let seen = Mutex<[String]>([])
        let hooks = DomainHostHooks(
            streamHandler: { _, _, warm, emit in
                emit(warm as? String ?? "none")
                return 0
            },
            onDispose: { warm in seen.withLock { $0.append("dispose:\(warm as? String ?? "none")") } },
            onConfigReload: { _, warm in seen.withLock { $0.append("reload:\(warm as? String ?? "none")") } }
        )
        let descriptor = DomainDescriptor(id: "mock_notes", makeWarmService: { _ in "warm" }, hostHooks: hooks)
        let warm = descriptor.makeWarmService?(WarmHostServiceContext())

        descriptor.hostHooks.onConfigReload?(.default, warm)
        try await descriptor.hostHooks.onDispose?(warm)
        #expect(seen.withLock { $0 } == ["reload:warm", "dispose:warm"])
    }
}
