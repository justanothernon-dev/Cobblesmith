import Foundation
import SmithCore
@preconcurrency import XPC

/// One connection carries the admission probe and the work it admits. Closing it cancels that peer's work.
package struct ModelListenerXPCClient: Sendable {
    package struct Fallback: Error {}
    private enum TransportFailure: Error { case invalid, interrupted }

    package typealias SendMessage = @Sendable (
        xpc_connection_t, xpc_object_t, @escaping @Sendable (xpc_object_t) -> Void
    ) -> Void

    private let send: SendMessage
    private let connect: @Sendable () throws -> xpc_connection_t
    private let expectedCommit: String
    private let readiness: Duration
    private let computeTimeout: Duration?

    package init(
        expectedCommit: String = SmithCore.buildCommit,
        readiness: Duration = ModelListenerXPC.readinessTimeout,
        computeTimeout: Duration? = nil,
        send: @escaping SendMessage = { peer, message, reply in
            xpc_connection_send_message_with_reply(peer, message, nil, reply)
        },
        connect: @escaping @Sendable () throws -> xpc_connection_t
    ) {
        self.expectedCommit = expectedCommit
        self.readiness = readiness
        self.computeTimeout = computeTimeout
        self.connect = connect
        self.send = send
    }

    package static func live() throws -> Self? {
        guard let requirement = try ModelListenerXPC.localRequirement() else { return nil }
        return Self {
            let peer = xpc_connection_create_mach_service(ModelListenerXPC.serviceName, nil, 0)
            guard xpc_connection_set_peer_code_signing_requirement(peer, requirement) == 0 else {
                xpc_connection_cancel(peer)
                throw ModelListenerXPC.untrusted
            }
            return peer
        }
    }

    private static var timeout: SmithError {
        SmithError(code: "ml_listener_timeout", message: "The Model Listener request exceeded its deadline.",
                   exitCode: .runtimeOrUncertainFailure)
    }

    private static var unreachable: SmithError {
        SmithError(code: "ml_listener_unreachable", message: "The Model Listener connection was lost.",
                   exitCode: .runtimeOrUncertainFailure, retrySafe: true)
    }

    private func exchange<Body: Codable & Sendable>(
        _ message: xpc_object_t, on peer: xpc_connection_t, until deadline: ContinuousClock.Instant,
        as type: Body.Type
    ) async throws -> (Body, Data?) {
        guard deadline > .now else { throw Self.timeout }
        let reply: xpc_object_t = try await AsyncTimeout.withTimeout(after: ContinuousClock.now.duration(to: deadline),
                                                                     timeoutError: Self.timeout) { completion in
            send(peer, message) { reply in
                if reply === XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT {
                    completion.resume(throwing: ModelListenerXPC.untrusted)
                } else if reply === XPC_ERROR_CONNECTION_INTERRUPTED {
                    completion.resume(throwing: TransportFailure.interrupted)
                } else if reply === XPC_ERROR_CONNECTION_INVALID {
                    completion.resume(throwing: TransportFailure.invalid)
                } else {
                    completion.resume(returning: reply)
                }
            }
            return { xpc_connection_cancel(peer) }
        }
        guard xpc_get_type(reply) == XPC_TYPE_DICTIONARY else { throw ModelListenerXPC.invalidMessage }
        let payload = try ModelListenerXPC.data(xpc_dictionary_get_value(reply, ModelListenerXPC.payloadKey))
        let decoder = JSONDecoder()
        // Read identity before decoding a body which may belong to an incompatible contract.
        guard try decoder.decode(ReplyIdentity.self, from: payload).commit == expectedCommit else {
            throw SmithError(code: "ml_version_mismatch", message: "The Model Listener build differs from cobble.",
                             exitCode: .usageError)
        }
        let envelope = try decoder.decode(ListenerReplyEnvelope<Body>.self, from: payload)
        guard (envelope.body == nil) != (envelope.error == nil) else { throw ModelListenerXPC.invalidMessage }
        if let error = envelope.error { throw error }
        guard let body = envelope.body else { throw ModelListenerXPC.invalidMessage }
        let audio = try xpc_dictionary_get_value(reply, ModelListenerXPC.audioKey).map { try ModelListenerXPC.data($0) }
        return (body, audio)
    }

    package func request<Payload: Encodable, Body: Codable & Sendable>(
        _ operation: ModelListenerOperation, _ payload: Payload, audio: Data? = nil, images: [Data] = [],
        as type: Body.Type
    ) async throws -> (Body, Data?) {
        let context = RequestContext(
            operation: operation,
            message: try Self.message(operation, payload, audio: audio, images: images),
            ping: try Self.message(.health, [String: String]()),
            budget: computeTimeout ?? .seconds(operation == .transcribe ? 3_600 : 600),
            initialReadinessDeadline: ContinuousClock.now + readiness
        )
        var state = RetryState()
        while true {
            do {
                return try await attempt(context, state: &state, as: type)
            } catch TransportFailure.interrupted {
                try state.recordInterrupted(initialReadinessDeadline: context.initialReadinessDeadline)
            } catch TransportFailure.invalid {
                throw state.invalidFailure()
            } catch let error as SmithError where error == Self.timeout && state.admitting {
                throw state.admitTimeoutFailure()
            }
        }
    }

    private struct RequestContext {
        let operation: ModelListenerOperation
        let message: xpc_object_t
        let ping: xpc_object_t
        let budget: Duration
        let initialReadinessDeadline: ContinuousClock.Instant
    }

    private struct RetryState {
        var computeDeadline: ContinuousClock.Instant?
        var admitRetried = false
        var computeRetried = false
        var admitting = true

        mutating func recordInterrupted(initialReadinessDeadline: ContinuousClock.Instant) throws {
            if let computeDeadline {
                guard !computeRetried, computeDeadline > .now else { throw ModelListenerXPCClient.unreachable }
                computeRetried = true
            } else {
                guard !admitRetried, initialReadinessDeadline > .now else { throw ModelListenerXPCClient.unreachable }
                admitRetried = true
            }
        }

        func invalidFailure() -> any Error {
            computeDeadline == nil && !admitRetried ? Fallback() : ModelListenerXPCClient.unreachable
        }

        func admitTimeoutFailure() -> any Error {
            computeDeadline != nil || admitRetried ? ModelListenerXPCClient.unreachable : Fallback()
        }
    }

    private func attempt<Body: Codable & Sendable>(
        _ context: RequestContext, state: inout RetryState, as type: Body.Type
    ) async throws -> (Body, Data?) {
        let peer = try connect()
        defer { xpc_connection_cancel(peer) }
        xpc_connection_set_event_handler(peer) { _ in }
        xpc_connection_activate(peer)
        state.admitting = true
        let readyBy = state.computeDeadline.map { min(.now + readiness, $0) } ?? context.initialReadinessDeadline
        if context.operation == .health {
            return try await retriableExchange(context.message, on: peer, until: readyBy, as: type)
        }
        let (health, _) = try await retriableExchange(context.ping, on: peer, until: readyBy, as: ListenerHealth.self)
        guard health.status == "ok", health.commit == expectedCommit else { throw ModelListenerXPC.invalidMessage }
        state.admitting = false
        let deadline = state.computeDeadline ?? (.now + context.budget)
        state.computeDeadline = deadline
        return try await retriableExchange(context.message, on: peer, until: deadline, as: type)
    }

    private func retriableExchange<Body: Codable & Sendable>(
        _ message: xpc_object_t, on peer: xpc_connection_t, until deadline: ContinuousClock.Instant, as type: Body.Type
    ) async throws -> (Body, Data?) {
        while true {
            do {
                return try await exchange(message, on: peer, until: deadline, as: type)
            } catch let error as ListenerWireError {
                switch error.code {
                case "capability_not_built": throw Fallback()
                case "model_compiling":
                    let remaining = ContinuousClock.now.duration(to: deadline)
                    guard remaining > .zero else { throw Self.timeout }
                    let seconds = min(max(1, error.retryAfterSeconds ?? 1), 3_600)
                    try await Task.sleep(for: min(.seconds(seconds), remaining))
                default:
                    throw SmithError(code: error.code, message: error.message,
                                     exitCode: SmithExitCode(rawValue: error.exitCode) ?? .runtimeOrUncertainFailure,
                                     remediation: error.remediation, retrySafe: error.retrySafe ?? false)
                }
            }
        }
    }

    private static func message(
        _ operation: ModelListenerOperation, _ payload: some Encodable, audio: Data? = nil, images: [Data] = []
    ) throws -> xpc_object_t {
        let message = xpc_dictionary_create_empty()
        xpc_dictionary_set_string(message, ModelListenerXPC.opKey, operation.rawValue)
        let json = try JSONEncoder().encode(payload)
        guard json.count <= ModelListenerXPC.maxJSONBytes else { throw ModelListenerXPC.invalidMessage }
        ModelListenerXPC.setData(json, key: ModelListenerXPC.payloadKey, in: message)
        if let audio { ModelListenerXPC.setData(audio, key: ModelListenerXPC.audioKey, in: message) }
        if !images.isEmpty {
            let array = xpc_array_create_empty()
            for image in images {
                image.withUnsafeBytes { xpc_array_append_value(array, xpc_data_create($0.baseAddress, $0.count)) }
            }
            xpc_dictionary_set_value(message, ModelListenerXPC.imagesKey, array)
        }
        return message
    }

    package func healthJSON() async throws -> JSONValue {
        let (health, _) = try await request(.health, [String: String](), as: ListenerHealth.self)
        return try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(health))
    }

    private struct ReplyIdentity: Decodable { let commit: String }
}

extension ListenerWireError: Error {}
