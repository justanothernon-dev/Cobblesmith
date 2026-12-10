@testable import CobbleMessages
import Foundation
import SmithCore
import SmithIdentity
import SmithSQLite
import SmithTestSupport
import SQLite3
import Testing

private var slice1RepoRoot: URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func readSource(_ relativePath: String) throws -> String {
    try String(contentsOf: slice1RepoRoot.appendingPathComponent(relativePath), encoding: .utf8)
}

extension UnifiedMessagesHostAcceptanceTests {
    @Test("S-01: Messages descriptor enforces allowDirect false, routes config direct via host, and drops sync bridge")
    func s01_hostOnlyDirectPolicyAndHostedWatchShutdown() async throws {
        let descriptor = CobbleMessagesDomain.descriptor
        #expect(descriptor.allowDirect == false)
        #expect(descriptor.hostIdleTimeout == nil)
        #expect(try DirectExecutionPolicy.shouldRunDirect(
            descriptor: descriptor, explicitDirect: nil, configDirect: true
        ) == false)

        let directError = #expect(throws: SmithError.self) {
            _ = try DirectExecutionPolicy.shouldRunDirect(
                descriptor: descriptor, explicitDirect: true, configDirect: false
            )
        }
        #expect(directError?.code == "direct_not_allowed")
        #expect(directError?.exitCode == .permissionOrGuardBlocked)

        #expect(!(try readSource("Sources/cobble/MessagesCommand.swift")).contains("MessagesAsyncBridge"))
        #expect(!(try readSource("Sources/cobble/MessagesWriteCommands.swift")).contains("func runDirect("))
        let coordinatorPath = "Sources/CobbleMessages/SecondaryInstance/MessagesHostCoordinator.swift"
        #expect(!(try readSource(coordinatorPath)).contains("finalizeDirectWrite"))

        for removed in [
            "Sources/CobbleMessages/SecondaryInstance/LiveSecondaryMessagesRuntime.swift",
            "Sources/CobbleMessages/SecondaryInstance/MessagesProcessProbe.swift",
            "Sources/CobbleMessages/SecondaryInstance/SecondaryMessagesRuntime.swift"
        ] {
            #expect(!FileManager.default.fileExists(atPath: slice1RepoRoot.appendingPathComponent(removed).path))
        }
        let broadcasterPath = "Sources/CobbleMessages/Watch/MessagesWatchBroadcaster.swift"
        #expect(FileManager.default.fileExists(atPath: slice1RepoRoot.appendingPathComponent(broadcasterPath).path))

        let broadcaster = MessagesWatchBroadcaster(upstream: FixtureMessagesWatchEngine())
        let service = MessagesWatchService(watchEngine: broadcaster, readEngine: FixtureMessagesReadEngine())
        let (emitted, stopGate) = (LockedLines(), StopGate())
        let watchTask = Task {
            try await service.run(
                MessagesWatchOptions(debounceMilliseconds: 0),
                emit: { emitted.append($0) },
                waitUntilCancelled: { await stopGate.wait() }
            )
        }
        #expect(try await waitUntil { emitted.contains(#""type":"ready""#) })
        stopGate.release()
        #expect(try await watchTask.value == .success)
        #expect(broadcaster.subscriberCount == 0)
    }
}

extension LiveSecondaryMessagesRuntimeTests {
    @Test("S-02: Secondary lifecycle is secondary-only, removes primary-instance flags, and keeps sync force cleanup")
    func s02_secondaryLifecycleHeldLeaseAndLegacyMigration() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s02-cli-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let primaryRejected = try await TestCLI.runIsolated(
            binary, ["messages", "send", "+14155550101", "--text", "hi", "--primary-instance"], home: home.path
        )
        #expect(
            primaryRejected.exitCode == SmithExitCode.usageError.rawValue,
            "Expected --primary-instance exit 2, got \(primaryRejected.exitCode): \(primaryRejected.stdout)"
        )

        for dir in ["Sources/CobbleMessages", "Sources/cobble"] {
            let root = slice1RepoRoot.appendingPathComponent(dir, isDirectory: true)
            let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
            while let url = enumerator?.nextObject() as? URL {
                guard url.pathExtension == "swift" else { continue }
                let source = try String(contentsOf: url, encoding: .utf8)
                #expect(!source.contains("COBBLE_MESSAGES_PRIMARY_INSTANCE"), "Stale env in \(url.lastPathComponent)")
                #expect(!source.contains("primary_controller_in_use"), "Stale error in \(url.lastPathComponent)")
                #expect(!source.contains("MessagesSecondaryController"), "Deleted type in \(url.lastPathComponent)")
            }
        }

        let coordinatorSource = try readSource("Sources/CobbleMessages/SecondaryInstance/MessagesHostCoordinator.swift")
        #expect(coordinatorSource.contains("secondary-messages-pid.json"))
        #expect(coordinatorSource.contains("secondaryProcesses"))
        #expect(coordinatorSource.contains("secondaryMessages"))
        #expect(coordinatorSource.contains("restartPrimaryMessages"))

        let hooks = try #require(CobbleMessagesDomain.descriptor.hostHooks)
        #expect(hooks.onForceCleanup != nil)
        #expect(hooks.onDispose != nil)
        #expect(hooks.onConfigReload != nil)
    }
}

extension MessagesDoctorDiagnosticTests {
    @Test("S-02: Doctor 3-arg inspectDiagnostics emits orphanedMessagesPids on full view and omits it on summary")
    func s02_orphanedPidsExcludeForeignLeases() throws {
        let snapshot = SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: [],
            permissions: PermissionSummary(
                contacts: .granted, fullDiskAccess: .granted, accessibility: .granted, automation: .onDemand
            ),
            phoneNumberMetadataReady: true,
            bundledSkills: []
        )
        let registry = DomainRegistry(descriptors: [CobbleMessagesDomain.descriptor])
        let full = try DoctorService(environment: FixtureSystemEnvironment(snapshot: snapshot), registry: registry)
            .evaluate(executionMode: .permissionHost, view: .full)
        #expect(full.orphanedMessagesPids.isEmpty)
        let fullData = try SmithRenderer.renderSingleton(full).stdout
        #expect(try #require(String(data: fullData, encoding: .utf8)).contains(#""orphanedMessagesPids""#))

        let summary = try DoctorService(environment: FixtureSystemEnvironment(snapshot: snapshot), registry: registry)
            .evaluate(executionMode: .permissionHost, view: .summary)
        let summaryData = try SmithRenderer.renderSingleton(summary).stdout
        #expect(!(try #require(String(data: summaryData, encoding: .utf8)).contains("orphanedMessagesPids")))

        let descriptorSource = try readSource("Sources/CobbleMessages/MessagesDomainDescriptor.swift")
        #expect(!descriptorSource.contains("LiveSecondaryMessagesRuntime"))
        #expect(!descriptorSource.contains("hostIdleTimeout:"))
    }
}

extension MessagesConfigCompatibilityTests {
    @Test("S-02: Messages config defaults secondaryIdleTimeout to 2h, ignores retired keys, validates retained keys")
    func s02_secondaryIdleTimeoutAndRetiredKeys() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s02-cfg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let registry = DomainRegistry(descriptors: [CobbleMessagesDomain.descriptor])
        #expect(CobbleMessagesConfig.default.autoMarkRead == true)
        #expect(CobbleMessagesConfig.default.secondaryIdleTimeout == "2h")
        #expect(CobbleMessagesConfig.default.resolvedSecondaryIdleSeconds == 7_200)

        let retired = try loadConfigJSON(
            """
            {"writeHostIdleSeconds": 90, "messages": {"autoMarkRead": false, "defaultDryRun": true,
              "primaryInstance": true, "writeHostIdleTimeout": "4m", "secondaryIdleTimeout": "never"}}
            """,
            name: "retired.json", in: dir, registry: registry
        )
        #expect(retired.messages.autoMarkRead == false)
        #expect(retired.messages.secondaryIdleTimeout == "never")
        #expect(retired.messages.resolvedSecondaryIdleSeconds == nil)
        #expect(retired.resolvedHostIdleSeconds == 90)

        for (index, json) in [
            #"{"messages": {}}"#, #"{"messages": null}"#, #"{"messages": {"autoMarkRead": false}}"#
        ].enumerated() {
            let loaded = try loadConfigJSON(json, name: "partial-\(index).json", in: dir, registry: registry)
            #expect(loaded.messages.secondaryIdleTimeout == "2h")
            #expect(loaded.messages.resolvedSecondaryIdleSeconds == 7_200)
        }

        for (name, json) in [
            ("bad-type.json", #"{"messages": {"autoMarkRead": "yes"}}"#),
            ("bad-duration.json", #"{"messages": {"secondaryIdleTimeout": "forever"}}"#)
        ] {
            let url = dir.appendingPathComponent(name)
            try Data(json.utf8).write(to: url)
            let error = #expect(throws: SmithError.self) {
                _ = try SmithConfigLoader.load(from: url, registry: registry)
            }
            #expect(error?.code == "invalid_config")
            #expect(error?.exitCode == .usageError)
            #expect(error?.message.contains(url.path) == true)
        }
    }

    private func loadConfigJSON(
        _ json: String, name: String, in dir: URL, registry: DomainRegistry
    ) throws -> SmithConfig {
        let url = dir.appendingPathComponent(name)
        try Data(json.utf8).write(to: url)
        return try SmithConfigLoader.load(from: url, registry: registry)
    }
}

extension MessagesSharedSQLiteAcceptanceTests {
    @Test("S-03: SQLiteChatStore removes attemptWriteProbeForTesting and separates all 4 SQLite error classes")
    func s03_fourClassSQLiteErrorSeparationAndNoWriteProbe() throws {
        let storeSource = try readSource("Sources/CobbleMessages/SQLiteChatStore.swift")
        #expect(!storeSource.contains("attemptWriteProbeForTesting"))
        #expect(storeSource.contains("mapDatabaseError"))
        #expect(!(try readSource("Sources/CobbleMessages/LiveBeeperMessagesEngine.swift"))
            .contains("func mapReadDatabaseError"))
        #expect(!(try readSource("Sources/CobbleMessages/Writes/LiveBeeperMessagesEngine+Writes.swift"))
            .contains("func mapDatabaseError("))

        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("s03-missing-\(UUID().uuidString).db")
        let missingError = #expect(throws: SmithError.self) {
            _ = try SQLiteChatStore(databaseURL: missingURL).isQueryOnlyEnabled()
        }
        #expect(missingError?.code == "messages_database_unavailable")
        #expect(missingError?.exitCode == .runtimeOrUncertainFailure)
        #expect(missingError?.missingPermission == nil)

        let deniedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("s03-denied-\(UUID().uuidString).db")
        try Data("x".utf8).write(to: deniedURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: deniedURL.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: deniedURL.path)
            try? FileManager.default.removeItem(at: deniedURL)
        }
        let deniedError = #expect(throws: SmithError.self) {
            _ = try SQLiteChatStore(databaseURL: deniedURL).isQueryOnlyEnabled()
        }
        #expect(deniedError?.exitCode == .permissionOrGuardBlocked)
        #expect(deniedError?.missingPermission == "full_disk_access")

        try verifyReadOnlyWriteProbeRefusal()
    }

    private func verifyReadOnlyWriteProbeRefusal() throws {
        let dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("s03-ro-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: dbURL) }
        var handle: OpaquePointer?
        try #require(sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        sqlite3_exec(handle, "CREATE TABLE t(id INTEGER PRIMARY KEY);", nil, nil, nil)

        let store = SQLiteChatStore(databaseURL: dbURL)
        let writeError = #expect(throws: SmithError.self) {
            try store.withReadOnlyDatabase { connection in
                try connection.execute("CREATE TABLE cobble_write_probe (value INTEGER)")
            }
        }
        #expect(writeError?.code == "messages_database_read_only_violation")
        #expect(writeError?.exitCode == .runtimeOrUncertainFailure)
        #expect(writeError?.retrySafe == false)
        #expect(writeError?.missingPermission == nil)

        let probeTables: [String] = try store.withReadOnlyDatabase { connection in
            try connection.query(
                "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'cobble_write_probe'"
            ) { $0.string(at: 0) ?? "" }
        }
        #expect(probeTables.isEmpty)
    }
}

private final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func append(_ line: String) { lock.withLock { values.append(line) } }
    func contains(_ needle: String) -> Bool { lock.withLock { values.contains { $0.contains(needle) } } }
}

private final class StopGate: @unchecked Sendable {
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    init() { (stream, continuation) = AsyncStream.makeStream(of: Void.self) }
    func wait() async { for await _ in stream {} }
    func release() { continuation.finish() }
}

private func waitUntil(timeout: Duration = .seconds(2), _ predicate: @Sendable () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if predicate() { return true }
        try await Task.sleep(for: .milliseconds(20))
    }
    return predicate()
}
