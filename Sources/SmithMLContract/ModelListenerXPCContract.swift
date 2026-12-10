import Foundation
import SmithCore
import XPC

public enum ModelListenerXPC {
    public static let serviceName = MLRuntimePaths.listenerLabel
    public static let defaultIdleTimeout = "15m"
    public static let readinessTimeout: Duration = .seconds(3)
    public static let maxAudioBytes = 104_857_600
    public static let maxClassifyBatchImages = 16
    public static let maxClassifyBatchBytes = 12 * 1024 * 1024
    public static let maxClassifyTextOnlyItems = 500
    public static let opKey = "op"
    public static let payloadKey = "payload"
    public static let audioKey = "audio"
    public static let imagesKey = "images"
}

public enum ModelListenerOperation: String, Codable, Sendable {
    case health, embed, classify, speak, transcribe
}

public struct ListenerEmbedRequest: Codable, Sendable, Equatable {
    public let texts: [String]
    public let offline: Bool

    package init(
        texts: [String],
        offline: Bool
    ) {
        self.texts = texts
        self.offline = offline
    }
}
public struct ListenerClassifyItemRequest: Codable, Sendable, Equatable {
    public let id: String?
    public let kind: ClassifySchemaKind
    public let optionKeys: [String]
    public let optionDescriptions: [String: String]?
    public let question: String?
    public let text: String
    public let imageIndex: Int?

    package init(
        id: String?,
        kind: ClassifySchemaKind,
        optionKeys: [String],
        optionDescriptions: [String: String]?,
        question: String?,
        text: String,
        imageIndex: Int?
    ) {
        self.id = id
        self.kind = kind
        self.optionKeys = optionKeys
        self.optionDescriptions = optionDescriptions
        self.question = question
        self.text = text
        self.imageIndex = imageIndex
    }
}
public struct ListenerClassifyRequest: Codable, Sendable, Equatable {
    public let items: [ListenerClassifyItemRequest]
    public let offline: Bool
    public let singleItem: Bool?

    package init(
        items: [ListenerClassifyItemRequest],
        offline: Bool,
        singleItem: Bool? = nil
    ) {
        self.items = items
        self.offline = offline
        self.singleItem = singleItem
    }
}
public struct ListenerSpeakRequest: Codable, Sendable, Equatable {
    public let text: String
    public let model: SpeechModelID
    public let voice: String?
    public let temperature: Float?
    public let format: SpeechAudioContainerFormat
    public let offline: Bool

    package init(
        text: String,
        model: SpeechModelID,
        voice: String?,
        temperature: Float? = nil,
        format: SpeechAudioContainerFormat,
        offline: Bool
    ) {
        self.text = text
        self.model = model
        self.voice = voice
        self.temperature = temperature
        self.format = format
        self.offline = offline
    }
}
public struct ListenerTranscribeRequest: Codable, Sendable, Equatable {
    public let filenameHint: String
    public let offline: Bool

    package init(
        filenameHint: String,
        offline: Bool
    ) {
        self.filenameHint = filenameHint
        self.offline = offline
    }
}

public struct ListenerReplyEnvelope<Body: Codable & Sendable>: Codable, Sendable {
    public let commit: String
    public let body: Body?
    public let error: ListenerWireError?

    package init(
        commit: String,
        body: Body?,
        error: ListenerWireError?
    ) {
        self.commit = commit
        self.body = body
        self.error = error
    }
}
public struct ListenerWireError: Codable, Sendable, Equatable {
    public let code: String
    public let message: String
    public let exitCode: Int32
    public let remediation: String?
    public let retrySafe: Bool?
    public let retryAfterSeconds: Int?

    package init(
        code: String,
        message: String,
        exitCode: Int32,
        remediation: String?,
        retrySafe: Bool?,
        retryAfterSeconds: Int?
    ) {
        self.code = code
        self.message = message
        self.exitCode = exitCode
        self.remediation = remediation
        self.retrySafe = retrySafe
        self.retryAfterSeconds = retryAfterSeconds
    }
}
public struct ListenerHealth: Codable, Sendable, Equatable {
    public struct LoadedModel: Codable, Sendable, Equatable {
        public let id: String
        public let computeUnits: String
        public let idleSeconds: Int

        package init(
            id: String,
            computeUnits: String,
            idleSeconds: Int
        ) {
            self.id = id
            self.computeUnits = computeUnits
            self.idleSeconds = idleSeconds
        }
    }
    public let status: String
    public let version: String
    public let commit: String
    public let pid: Int32
    public let uptimeSeconds: Int
    public let residentBytes: UInt64
    public let idleSecondsRemaining: Int
    public let traits: [String]
    public let compilingModels: [String]
    public let loadedModels: [LoadedModel]

    package init(
        status: String,
        version: String,
        commit: String,
        pid: Int32,
        uptimeSeconds: Int,
        residentBytes: UInt64,
        idleSecondsRemaining: Int,
        traits: [String],
        compilingModels: [String],
        loadedModels: [LoadedModel]
    ) {
        self.status = status
        self.version = version
        self.commit = commit
        self.pid = pid
        self.uptimeSeconds = uptimeSeconds
        self.residentBytes = residentBytes
        self.idleSecondsRemaining = idleSecondsRemaining
        self.traits = traits
        self.compilingModels = compilingModels
        self.loadedModels = loadedModels
    }
}
public struct ListenerSpeakReply: Codable, Sendable, Equatable {
    public let format: SpeechAudioContainerFormat
    public let model: SpeechModelID
    public let voice: String
    public let durationSeconds: Double

    package init(
        format: SpeechAudioContainerFormat,
        model: SpeechModelID,
        voice: String,
        durationSeconds: Double
    ) {
        self.format = format
        self.model = model
        self.voice = voice
        self.durationSeconds = durationSeconds
    }
}

package extension ModelListenerXPC {
    static let maxJSONBytes = 12 * 1024 * 1024

    static var invalidMessage: SmithError {
        SmithError(code: "invalid_listener_message", message: "Invalid Model Listener message.", exitCode: .usageError)
    }

    static var untrusted: SmithError {
        SmithError(code: "listener_peer_untrusted", message: "Could not authenticate the Model Listener peer.",
                   exitCode: .permissionOrGuardBlocked)
    }

    static func localRequirement() throws -> String? {
        do {
            switch try LivePeerCodeVerifier.xpcPeerSigningPolicy() {
            case .signed(let requirement): return requirement
            case .adHocOrUnsigned: return nil
            }
        } catch { throw untrusted }
    }

    static var signingRequired: SmithError {
        SmithError(code: "listener_signing_required",
                   message: "The Model Listener requires a certificate-signed install.",
                   exitCode: .permissionOrGuardBlocked)
    }

    static func setData(_ data: Data, key: String, in dictionary: xpc_object_t) {
        data.withUnsafeBytes { xpc_dictionary_set_data(dictionary, key, $0.baseAddress, $0.count) }
    }

    static func data(_ object: xpc_object_t?, limit: Int = .max) throws -> Data {
        guard let object, xpc_get_type(object) == XPC_TYPE_DATA,
              xpc_data_get_length(object) <= limit else { throw invalidMessage }
        let count = xpc_data_get_length(object)
        guard count > 0, let pointer = xpc_data_get_bytes_ptr(object) else { return Data() }
        return Data(bytes: pointer, count: count)
    }
}
