import ArgumentParser
import Dispatch
import Foundation
import SmithCore
import CobbleMessages

struct Watch: CobbleStreamingCommand {
    static let configuration = CommandConfiguration(
        commandName: "watch",
        abstract: "Stream Messages events as one JSON object per line until interrupted.",
        discussion: """
        Passive, read-only and live-only: nothing is marked read, no state is kept on disk, and nothing from \
        before the ready line is replayed. To catch up after downtime, start watch first, buffer lines after \
        ready, read list --since and get --since (following nextCursor), then apply the buffered lines.
        """
    )

    @OptionGroup var options: CobbleOptions
    var domain: DomainDescriptor? { CobbleMessagesDomain.descriptor }

    @Option(
        name: .customLong("in"),
        help: "Only this Conversation (Conversation ID, Handle, Contact Card name, or group title). Repeatable."
    )
    var conversations: [String] = []

    @Option(
        name: .customLong("events"),
        help: "Event types to emit, comma-separated or repeated (ready and warning always pass). Default: all."
    )
    var events: [String] = []

    @Option(name: .customLong("debounce-ms"), help: "Window for merging repeated conversation.updated lines.")
    var debounceMs = 250

    func validate() throws {
        do {
            _ = try watchOptions()
        } catch let error as SmithError {
            throw ValidationError(error.message)
        }
    }

    func watchOptions() throws -> MessagesWatchOptions {
        guard debounceMs >= 0 else {
            throw SmithError(code: "usage_error", message: "--debounce-ms must be 0 or more.", exitCode: .usageError)
        }
        return MessagesWatchOptions(
            chatTargets: conversations,
            eventTypes: try MessagesWatchOptions.parseEventTypes(events),
            debounceMilliseconds: debounceMs
        )
    }

    func runStreaming(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        emit: @escaping @Sendable (String) -> Void
    ) async throws -> Int32 {
        let watchOptions = try watchOptions()
        let interrupt = WatchInterrupt()
        defer { interrupt.restore() }
        return try await MessagesWarmService().watchService.run(watchOptions, emit: emit) {
            await interrupt.wait()
        }.rawValue
    }
}

extension Watch {
    /// `messages watch` is the one host stream; it joins the registered Messages domain's hooks and runs on
    /// that domain's warm watch service.
    static func registerStreamHandler(in registry: DomainRegistry = .shared) {
        guard var descriptor = registry.descriptor(for: CobbleMessagesDomain.descriptor.id) else { return }
        descriptor.hostHooks.streamHandler = { request, _, warmService, emit in
            guard let watch = try Cobble.parseAsRoot(request.arguments) as? Watch else { return nil }
            guard let service = warmService as? MessagesWarmService else {
                throw SmithError(code: "unsupported_stream", message: "Unknown host stream.", exitCode: .usageError)
            }
            return try await service.watchService.run(watch.watchOptions(), emit: emit) {
                // The server cancels the handler on peer EOF or host shutdown.
                let signal = AsyncStream<Void> { _ in }
                for await _ in signal {}
            }.rawValue
        }
        registry.register(descriptor)
    }
}

/// Turns SIGINT and SIGTERM into a clean end of the watch (both in `--direct` runs and inside the
/// Permission Host, where the caller forwards SIGTERM) so the engine stops and the process exits 0.
final class WatchInterrupt: @unchecked Sendable {
    private static let signals = [SIGINT, SIGTERM]

    private let stream: AsyncStream<Void>
    private let sources: [any DispatchSourceSignal]

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        self.stream = stream
        let queue = DispatchQueue(label: "cobble.messages.watch.signals")
        sources = Self.signals.map { number in
            // Dispatch only sees a signal whose default action is suppressed.
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { continuation.finish() }
            source.resume()
            return source
        }
    }

    func wait() async {
        for await _ in stream {}
    }

    func restore() {
        sources.forEach { $0.cancel() }
        Self.signals.forEach { signal($0, SIG_DFL) }
    }
}
