import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Dynamic Domain Registry and Doctor Map Acceptance")
struct DynamicDomainRegistryAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("SmithCore has zero EventKit or Photos imports and zero Reminders-only model files")
    func smithCoreDropsDomainFrameworkImportsAndRemindersModels() throws {
        let coreDir = repoRoot.appendingPathComponent("Sources/SmithCore", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: coreDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        #expect(!files.map(\.lastPathComponent).contains("RemindersCoreModels.swift"))

        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            #expect(!source.contains("import EventKit"), "Unexpected EventKit import in \(file.lastPathComponent)")
            #expect(!source.contains("import Photos"), "Unexpected Photos import in \(file.lastPathComponent)")
        }
    }

    @Test("Custom DomainDescriptor surfaces automatically in doctor permissions map and config validation")
    func customDomainDescriptorSurfacesInDoctorAndConfig() throws {
        let registry = DomainRegistry(descriptors: [Self.makeMockNotesDescriptor()])
        let snapshot = SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: [],
            permissions: PermissionSummary([
                "accessibility": "granted",
                "automation": "on_demand",
                "contacts": "granted",
                "fullDiskAccess": "granted"
            ]),
            phoneNumberMetadataReady: true,
            bundledSkills: ["photos"]
        )
        let env = FixtureSystemEnvironment(snapshot: snapshot, isInteractiveTTY: false)
        let report = try DoctorService(environment: env, registry: registry).evaluate(executionMode: .permissionHost)
        #expect(report.healthy == false)
        #expect(report.remediations.contains("Enable Mock Notes in System Settings."))

        let encoded = try JSONEncoder().encode(report)
        let json = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        let perms = json?["permissions"] as? [String: String]
        #expect(perms?["mockNotes"] == "denied")

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-dom-cfg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let badURL = dir.appendingPathComponent("config.json")
        try Data(#"{"mock_notes":{"folder":"   "}}"#.utf8).write(to: badURL)
        do {
            _ = try SmithConfigLoader.load(from: badURL, registry: registry)
            Issue.record("Expected custom domain config validation failure")
        } catch let error as SmithError {
            #expect(error.code == "invalid_config")
        }
    }

    @Test("SmithConfigLoader validates all registered domains once, skips explicit null, and keeps timeout precedence")
    func multiDomainConfigValidationAndTimeoutPrecedence() throws {
        let domainA = DomainDescriptor(
            id: "alpha_domain",
            hostIdleTimeout: { data in
                (try? JSONDecoder().decode([String: String].self, from: data))?["idle"]
            }
        )
        let domainB = DomainDescriptor(
            id: "beta_domain",
            validateConfig: { rawData, url in
                let decoded = try? JSONDecoder().decode([String: Bool].self, from: rawData)
                if decoded?["invalid"] == true {
                    throw SmithError(
                        code: "invalid_config",
                        message: "beta_domain invalid in \(url.path)",
                        exitCode: .usageError
                    )
                }
            }
        )
        let registry = DomainRegistry(descriptors: [domainA, domainB])
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-multi-cfg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let failingURL = dir.appendingPathComponent("failing.json")
        try Data(#"{"alpha_domain":{"idle":"5m"},"beta_domain":{"invalid":true}}"#.utf8).write(to: failingURL)
        let err = #expect(throws: SmithError.self) {
            _ = try SmithConfigLoader.load(from: failingURL, registry: registry)
        }
        #expect(err?.code == "invalid_config")

        let nullSectionURL = dir.appendingPathComponent("null-section.json")
        try Data(#"{"alpha_domain":{"idle":"5m"},"beta_domain":null,"writeHostIdleSeconds":90}"#.utf8)
            .write(to: nullSectionURL)
        let loaded = try SmithConfigLoader.load(from: nullSectionURL, registry: registry)
        #expect(loaded.resolvedHostIdleSeconds == 300)
        #expect(loaded.domainConfigs["beta_domain"] == nil)
    }

    private static func makeMockNotesDescriptor() -> DomainDescriptor {
        DomainDescriptor(
            id: "mock_notes",
            writeLane: "mock_notes",
            allowDirect: false,
            inspectPermissions: { _, _ in
                [
                    DomainPermissionProbe(
                        key: "mockNotes",
                        status: "denied",
                        isHealthy: false,
                        doctorRemediations: ["Enable Mock Notes in System Settings."]
                    )
                ]
            },
            validateConfig: { rawData, url in
                let obj = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any]
                if (obj?["folder"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                    throw SmithError(
                        code: "invalid_config",
                        message: "mock_notes.folder must be non-blank in \(url.path).",
                        exitCode: .usageError
                    )
                }
            }
        )
    }

    @Test("CLI cobble doctor --direct emits deterministically sorted dynamic per-app permissions map")
    func cliDoctorEmitsSortedDynamicPermissionsMap() async throws {
        let binary = try await locateCobbleBinary()
        let output = try await TestProcess.run(
            executable: binary,
            arguments: ["doctor", "--direct"],
            standardInput: .nullDevice
        )
        #expect(output.exitCode == 0)
        let root = try JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any]
        let permissions = root?["permissions"] as? [String: String]
        #expect(permissions != nil)
        let requiredKeys: Set<String> = [
            "accessibility", "automation", "calendars", "contacts",
            "fullDiskAccess", "notesAutomation", "photos", "reminders"
        ]
        let presentKeys = Set(permissions?.keys.map { $0 } ?? [])
        #expect(presentKeys.isSuperset(of: requiredKeys))

        if let range = output.stdout.range(of: #""permissions":{"#) {
            let tail = output.stdout[range.upperBound...]
            if let end = tail.firstIndex(of: "}") {
                let pairs = tail[..<end].split(separator: ",").compactMap { pair -> String? in
                    pair.split(separator: ":").first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
                }
                #expect(pairs == pairs.sorted())
            }
        }
    }

    private func locateCobbleBinary() async throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/cobble"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/cobble")
        ]
        for url in candidates where FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        _ = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--product", "cobble"],
            workingDirectory: repoRoot
        )
        for url in candidates where FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        throw SmithError(code: "binary_not_found", message: "Built cobble binary not found.")
    }
}
