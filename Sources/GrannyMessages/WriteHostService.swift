import Foundation
import GrannyCore

/// Orchestrates `send`, `new`, and warm write-host management (`stop-host`) above `MessagesWriteEngine`.
/// Note: Beeper's `PlatformAPI.sendMessage` internally retries once (twice for replies) and waits up to
/// 45 s for `chat.db`, so this service adds zero outer retry loop on Uncertain Writes.
public struct MessagesWriteService: Sendable {
    private let writeEngine: any MessagesWriteEngine
    private let readEngine: any MessagesReadEngine
    private let contactResolver: ContactResolver
    private let runtime: any WriteHostRuntime
    private let config: GrannyConfig

    public init(
        writeEngine: any MessagesWriteEngine,
        readEngine: any MessagesReadEngine,
        contactResolver: ContactResolver = ContactResolver(),
        runtime: any WriteHostRuntime,
        config: GrannyConfig = .default
    ) {
        self.writeEngine = writeEngine
        self.readEngine = readEngine
        self.contactResolver = contactResolver
        self.runtime = runtime
        self.config = config
    }

    public func send(
        _ options: MessagesSendOptions
    ) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        _ = (options, writeEngine, readEngine, contactResolver, runtime, config)
        throw GrannyError(
            code: "not_implemented",
            message: "MessagesWriteService.send is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func createConversation(
        _ options: MessagesNewOptions
    ) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        _ = (options, writeEngine, readEngine, contactResolver, runtime, config)
        throw GrannyError(
            code: "not_implemented",
            message: "MessagesWriteService.createConversation is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}

/// Wire request sent over the warm `Granny.app` local Unix domain socket.
public struct WriteHostWireRequest: Codable, Sendable, Equatable {
    public let action: String
    public let payload: Data

    public init(action: String, payload: Data = Data()) {
        self.action = action
        self.payload = payload
    }
}

/// Wire response returned by the warm `Granny.app` local Unix domain socket.
public struct WriteHostWireResponse: Codable, Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String

    public init(exitCode: Int32, stdout: String) {
        self.exitCode = exitCode
        self.stdout = stdout
    }
}

/// On-demand, auto-expiring Unix-socket write host owning serialized Messages write execution.
public final class MessagesWriteHostServer: @unchecked Sendable {
    public typealias CommandHandler = @Sendable (WriteHostWireRequest) async -> WriteHostWireResponse

    private let paths: WriteHostPaths
    private let runtime: any WriteHostRuntime
    private let idleTimeoutSeconds: Int?
    private let busyWaitMilliseconds: Int
    private let onDispose: @Sendable () async -> Void
    private let handler: CommandHandler

    public init(
        paths: WriteHostPaths,
        runtime: any WriteHostRuntime,
        idleTimeoutSeconds: Int? = 7200,
        busyWaitMilliseconds: Int = 5000,
        onDispose: @escaping @Sendable () async -> Void,
        handler: @escaping CommandHandler
    ) {
        self.paths = paths
        self.runtime = runtime
        self.idleTimeoutSeconds = idleTimeoutSeconds
        self.busyWaitMilliseconds = busyWaitMilliseconds
        self.onDispose = onDispose
        self.handler = handler
    }

    public func start() throws {
        _ = (paths, runtime, idleTimeoutSeconds, busyWaitMilliseconds, onDispose, handler)
        throw GrannyError(
            code: "not_implemented",
            message: "MessagesWriteHostServer.start is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func stop() async {
        await onDispose()
    }
}

/// Client talking to a warm `MessagesWriteHostServer` over `AF_UNIX`.
public struct MessagesWriteHostClient: Sendable {
    private let paths: WriteHostPaths

    public init(paths: WriteHostPaths) {
        self.paths = paths
    }

    public func send(_ request: WriteHostWireRequest) throws -> WriteHostWireResponse {
        _ = (request, paths)
        throw GrannyError(
            code: "not_implemented",
            message: "MessagesWriteHostClient.send is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func stopHost() throws -> WriteHostStopResult {
        _ = paths
        throw GrannyError(
            code: "not_implemented",
            message: "MessagesWriteHostClient.stopHost is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
