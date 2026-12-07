import AppKit
import Foundation
import SmithCore
import Synchronization

public struct LiveNotesAppLauncher: NotesAppLaunching {
    private static let flights = NotesLaunchFlights()
    private static let bundle = "com.apple.Notes"

    private let launchIfNeeded: Bool

    public init(launchIfNeeded: Bool = true) {
        self.launchIfNeeded = launchIfNeeded
    }

    public func ensureReadyForWrite(storeRootURL: URL, environment: any SystemEnvironment) async throws {
        try Self.checkAccess(environment)
        // Hosted writes have already warmed up on the concurrent lane. If Notes quit in between,
        // fail before dispatch instead of spending the serialized lane budget launching it again.
        if !launchIfNeeded {
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundle).isEmpty else {
                throw NotesErrors.storeNotReady("Notes closed after write preparation.")
            }
            return
        }
        try await Self.flights.wait(for: storeRootURL) {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            try await Self.startHiddenAsync(until: deadline)
            let locator = NotesStoreLocator(.init(storeRootURL: storeRootURL, environment: environment))
            while ContinuousClock.now < deadline {
                do {
                    _ = try locator.withSnapshot(requireWAL: true, checkPermissions: false) {
                        try $0.query("SELECT Z_VERSION FROM Z_METADATA")
                    }
                    return
                } catch let error as SmithError where error.code == "notes_store_not_ready" {
                    try await Task.sleep(until: min(deadline, .now.advanced(by: .milliseconds(20))),
                                         clock: .continuous)
                }
            }
            throw NotesErrors.storeNotReady("The Notes WAL did not open within five seconds.")
        }
        try Self.checkAccess(environment)
    }

    private static func checkAccess(_ environment: any SystemEnvironment) throws {
        let access = environment.automationAccess(bundleIdentifier: bundle)
        if access == .denied || access == .restricted { throw NotesErrors.automationDenied }
    }

    public func launchHiddenForAuthorization() throws {
        try Self.startHidden(until: .now.advanced(by: .seconds(5)))
    }

    private static func startHiddenAsync(until deadline: ContinuousClock.Instant) async throws {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty else { return }
        let (stream, continuation) = AsyncThrowingStream<Bool, any Error>.makeStream()
        let openTask = Task {
            do {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                configuration.addsToRecentItems = false
                _ = try await NSWorkspace.shared.openApplication(
                    at: URL(fileURLWithPath: "/System/Applications/Notes.app"),
                    configuration: configuration
                )
                continuation.yield(true)
                continuation.finish()
            } catch {
                continuation.finish(
                    throwing: NotesErrors.storeNotReady("Notes could not be launched in the background.")
                )
            }
        }
        let timerTask = Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            continuation.yield(false)
            continuation.finish()
        }
        defer {
            openTask.cancel()
            timerTask.cancel()
        }
        var opened = false
        for try await value in stream {
            opened = value
            break
        }
        guard opened else { throw NotesErrors.storeNotReady("Notes could not be launched in the background.") }
    }

    private static func startHidden(until deadline: ContinuousClock.Instant) throws {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        let opened = Mutex(false)
        let signal = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Notes.app"),
                                           configuration: configuration) { app, _ in
            opened.withLock { $0 = app != nil }
            signal.signal()
        }
        let remaining = ContinuousClock.now.duration(to: deadline).components
        let seconds = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
        guard signal.wait(timeout: .now() + max(0, seconds)) == .success, opened.withLock({ $0 }) else {
            throw NotesErrors.storeNotReady("Notes could not be launched in the background.")
        }
    }
}

private actor NotesLaunchFlights {
    private var pending: [URL: Task<Void, Error>] = [:]

    func wait(for root: URL, start: @escaping @Sendable () async throws -> Void) async throws {
        if let flight = pending[root] { return try await flight.value }
        let flight = Task { try await start() }
        pending[root] = flight
        defer { pending[root] = nil }
        try await flight.value
    }
}
