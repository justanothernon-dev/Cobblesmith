import Foundation
import SmithCore
import SmithIdentity

/// Self-registration descriptor for Apple Messages.
public enum CobbleMessagesDomain {
    /// The doctor key carrying PIDs of hidden Messages instances no running host owns.
    static let orphanedInstancesKey = "orphanedMessagesPids"

    public static let descriptor = DomainDescriptor(
        id: "messages",
        writeLane: "messages",
        capabilityLevels: ["r", "rw"],
        allowDirect: true,
        inspectPermissions: { _, _ in [] },
        validateConfig: CobbleMessagesConfig.validate,
        hostIdleTimeout: CobbleMessagesConfig.hostIdleTimeout,
        makeWarmService: { context in
            MessagesWarmService(contactResolver: context.shared(ContactResolver.self) ?? ContactResolver())
        },
        inspectDiagnostics: { _, environment in
            let pids = environment.isLiveEnvironment ? LiveWriteHostRuntime().detectOrphanedSecondaryPIDs() : []
            return [orphanedInstancesDiagnostic(pids)]
        },
        hostHooks: DomainHostHooks(
            onDispose: { warm in
                try await (warm as? MessagesWarmService)?.coordinator.shutdown()
                await LiveBeeperMessagesEngine.shutdown()
            },
            onConfigReload: { config, warm in (warm as? MessagesWarmService)?.coordinator.configDidReload(config) },
            onForceCleanup: { try LiveWriteHostRuntime().cleanOwnershipJournal() }
        )
    )

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
    }

    /// Always reports the list, empty when clean, so `cobble doctor --full` keeps the key.
    static func orphanedInstancesDiagnostic(_ pids: [Int32]) -> DomainDoctorDiagnostic {
        let sorted = Array(Set(pids)).sorted()
        var remediations: [String] = []
        if !sorted.isEmpty {
            let list = sorted.map(String.init).joined(separator: ", ")
            let noun = sorted.count == 1 ? "process" : "processes"
            remediations = ["Found orphaned hidden Messages \(noun) (PID \(list)). Run cobble stop-host to reclaim."]
        }
        return DomainDoctorDiagnostic(
            key: orphanedInstancesKey, payload: try? JSONEncoder().encode(sorted), remediations: remediations
        )
    }
}

/// The Messages engines, coordinator and watch fan-out one process keeps alive together: the Permission
/// Host's warm service, or a fresh set for a single in-process run.
public struct MessagesWarmService: Sendable {
    public let coordinator: MessagesHostCoordinator
    public let extendedReads: MessagesExtendedReadService
    public let watchService: MessagesWatchService

    public init(
        contactResolver: ContactResolver = ContactResolver(),
        runtime: LiveWriteHostRuntime = LiveWriteHostRuntime()
    ) {
        let store = SQLiteChatStore()
        let reads = LiveBeeperMessagesEngine(chatStore: store)
        let writes = LiveBeeperMessagesWriteEngine(chatStore: store, runtime: runtime)
        let watch = MessagesWatchBroadcaster(upstream: LiveBeeperMessagesWatchEngine(chatStore: store))
        coordinator = MessagesHostCoordinator(
            readEngine: reads, writeEngine: writes, advancedWriteEngine: writes,
            watchBroadcaster: watch, contactResolver: contactResolver, runtime: runtime,
            secondaryController: LiveMessagesSecondaryController(engine: writes)
        )
        extendedReads = MessagesExtendedReadService(
            engine: LiveBeeperMessagesEngine(chatStore: store, extendedHistory: true),
            indexStore: store, contactResolver: contactResolver
        )
        watchService = MessagesWatchService(watchEngine: watch, watchStore: store, readEngine: reads,
                                           contactResolver: contactResolver)
    }
}

public extension DoctorReport {
    /// PIDs of hidden Messages instances left behind by a host that no longer runs.
    var orphanedMessagesPids: [Int32] {
        diagnostic([Int32].self, forKey: CobbleMessagesDomain.orphanedInstancesKey) ?? []
    }
}
