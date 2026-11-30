import Darwin
import Foundation

/// Registers process-wide SIGINT/SIGTERM/SIGHUP cleanup callbacks shared across Permission Host and domain modules.
public enum GrannySignalCleanup {
    public static var isTerminating: Bool {
        PermissionHostSignalCleanup.shared.isTerminating
    }

    public static func register(_ cleanup: @escaping @Sendable () -> Void) -> UUID {
        PermissionHostSignalCleanup.shared.register(cleanup)
    }

    public static func unregister(_ token: UUID) {
        PermissionHostSignalCleanup.shared.unregister(token)
    }
}

/// Runs registered cleanups on SIGINT/SIGTERM/SIGHUP, then lets the signal take its previous effect.
final class PermissionHostSignalCleanup: @unchecked Sendable {
    static let shared = PermissionHostSignalCleanup()
    private static let handledSignals: [Int32] = [SIGINT, SIGTERM, SIGHUP]

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "granny.permission-host.signals")
    private var cleanups: [UUID: @Sendable () -> Void] = [:]
    private var sources: [DispatchSourceSignal] = []
    private var previous: [Int32: sig_t] = [:]
    private var terminating = false

    var isTerminating: Bool {
        lock.withLock { terminating }
    }

    func register(_ cleanup: @escaping @Sendable () -> Void) -> UUID {
        let token = UUID()
        lock.withLock {
            cleanups[token] = cleanup
            if sources.isEmpty {
                install()
            }
        }
        return token
    }

    func unregister(_ token: UUID) {
        lock.withLock {
            cleanups[token] = nil
            guard cleanups.isEmpty else { return }
            sources.forEach { $0.cancel() }
            sources = []
            for number in Self.handledSignals {
                signal(number, previous[number] ?? SIG_DFL)
            }
            previous = [:]
        }
    }

    private func install() {
        for number in Self.handledSignals {
            // Dispatch only sees a signal whose default action is suppressed.
            previous[number] = signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { [self] in handle(number) }
            source.resume()
            sources.append(source)
        }
    }

    private func handle(_ number: Int32) {
        let (pending, prior) = lock.withLock { () -> ([@Sendable () -> Void], sig_t?) in
            terminating = true
            return (Array(cleanups.values), previous[number])
        }
        pending.forEach { $0() }
        signal(number, prior ?? SIG_DFL)
        kill(getpid(), number)
    }
}
