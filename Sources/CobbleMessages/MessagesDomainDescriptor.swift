import AppKit
import Darwin
import Foundation
import SmithCore
import SmithIdentity

/// Self-registration descriptor for Apple Messages. Messages runs only inside the Permission Host.
public enum CobbleMessagesDomain {
    /// The doctor key carrying PIDs of hidden Messages instances no live process holds a lease on.
    static let orphanedInstancesKey = "orphanedMessagesPids"

    public static let descriptor = DomainDescriptor(
        id: "messages",
        writeLane: "messages",
        validateConfig: CobbleMessagesConfig.validate,
        makeWarmService: { context in
            MessagesWarmService(contactResolver: context.shared(ContactResolver.self) ?? ContactResolver())
        },
        inspectDiagnostics: { _, environment, _ in
            let pids = environment.isLiveEnvironment ? MessagesHostCoordinator.orphanedSecondaryPIDs() : []
            return [orphanedInstancesDiagnostic(pids)]
        },
        hostHooks: DomainHostHooks(
            onDispose: { warm in
                try await (warm as? MessagesWarmService)?.coordinator.shutdown()
                await LiveBeeperMessagesEngine.shutdown()
            },
            onConfigReload: { config, warm in (warm as? MessagesWarmService)?.coordinator.configDidReload(config) },
            onForceCleanup: { MessagesHostCoordinator.forceCleanup() }
        )
    )

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
    }

    /// Always reports the list, empty when clean, so `cobble doctor --view full` keeps the key.
    static func orphanedInstancesDiagnostic(_ pids: [Int32]) -> DomainDoctorDiagnostic {
        let sorted = Array(Set(pids)).sorted()
        var remediations: [String] = []
        if !sorted.isEmpty {
            let list = sorted.map(String.init).joined(separator: ", ")
            let (noun, pronoun) = sorted.count == 1 ? ("process", "it") : ("processes", "them")
            remediations = ["Found orphaned hidden Messages \(noun) (PID \(list)) that no app holds a lease on. "
                + "Quit \(pronoun) in Activity Monitor."]
        }
        return DomainDoctorDiagnostic(
            key: orphanedInstancesKey, payload: try? JSONEncoder().encode(sorted), remediations: remediations
        )
    }
}

/// The Messages engines, coordinator and watch fan-out the Permission Host keeps alive together.
public struct MessagesWarmService: Sendable {
    public let coordinator: MessagesHostCoordinator
    public let watchService: MessagesWatchService

    public init(contactResolver: ContactResolver = ContactResolver()) {
        let store = SQLiteChatStore()
        let reads = LiveBeeperMessagesEngine(chatStore: store, extendedHistory: true)
        let writes = LiveBeeperMessagesWriteEngine(chatStore: store, contactResolver: contactResolver)
        let watch = MessagesWatchBroadcaster(upstream: LiveBeeperMessagesWatchEngine(chatStore: store))
        coordinator = MessagesHostCoordinator(
            readEngine: reads, indexStore: store, writeEngine: writes, writeReadEngine: writes,
            watchBroadcaster: watch, contactResolver: contactResolver
        )
        watchService = MessagesWatchService(watchEngine: watch, readEngine: reads,
                                           contactResolver: contactResolver)
    }
}

public extension DoctorReport {
    /// PIDs of hidden Messages instances with no live lease holder, excluding foreign-leased ones.
    var orphanedMessagesPids: [Int32] {
        diagnostic([Int32].self, forKey: CobbleMessagesDomain.orphanedInstancesKey) ?? []
    }
}

/// The live macOS process, LaunchServices and `flock` facts behind `MessagesHostCoordinator`.
extension MessagesSecondaryProbe {
    static var live: Self {
        let startTime: @Sendable (Int32) -> Double? = {
            ProcessInspection.startTimeMicroseconds($0).map { Double($0) / 1_000_000 }
        }
        let facts: @Sendable (NSRunningApplication) -> MessagesProcessFacts? = { app in
            startTime(app.processIdentifier).map {
                .init(pid: app.processIdentifier, startTime: $0, bundleIdentifier: app.bundleIdentifier,
                      isRegular: app.activationPolicy == .regular)
            }
        }
        return Self(
            messagesProcesses: {
                NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).compactMap(facts)
            },
            process: { NSRunningApplication(processIdentifier: $0).flatMap(facts) },
            startTime: startTime,
            holders: { path in
                let size = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path, 0, nil, 0)
                guard size > 0 else { return [] }
                var pids = [pid_t](repeating: 0, count: Int(size) / MemoryLayout<pid_t>.stride)
                let bytes = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path, 0, &pids, size)
                return Set(pids.prefix(max(0, Int(bytes)) / MemoryLayout<pid_t>.stride).filter { $0 > 0 })
            },
            signal: { kill($0, $1) == 0 ? 0 : errno },
            isScreenLocked: MessagesHostCoordinator.isScreenLocked,
            now: { Date() },
            currentPID: getpid(),
            currentUID: getuid(),
            lockDirectory: URL(fileURLWithPath: "/private/tmp", isDirectory: true),
            stateDirectory: PermissionHostPaths.default().stateURL.deletingLastPathComponent()
        )
    }
}
