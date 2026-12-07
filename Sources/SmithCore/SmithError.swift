import Foundation

/// Candidate Contact Card, Calendar, or Voice Memo target returned when a query is ambiguous.
public struct SmithCandidate: Codable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let handles: [String]
    public let title: String?
    public let source: String?
    public let date: Date?
    public let duration: TimeInterval?
    public let local: Bool?

    public init(id: String, displayName: String, handles: [String] = []) {
        self.id = id
        self.displayName = displayName
        self.handles = handles
        self.title = nil
        self.source = nil
        self.date = nil
        self.duration = nil
        self.local = nil
    }

    public init(id: String, title: String, source: String) {
        self.id = id
        self.displayName = ""
        self.handles = []
        self.title = title
        self.source = source
        self.date = nil
        self.duration = nil
        self.local = nil
    }

    public init(
        id: String,
        title: String,
        date: Date? = nil,
        duration: TimeInterval? = nil,
        local: Bool
    ) {
        self.id = id
        self.displayName = ""
        self.handles = []
        self.title = title
        self.source = nil
        self.date = date
        self.duration = duration
        self.local = local
    }
}

/// Preview of an unseen Message returned when `--expect-latest` blocks a write pre-dispatch.
public struct SmithErrorMessagePreview: Codable, Sendable, Equatable {
    public let id: String
    public let timestamp: String
    public let sender: String
    public let text: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case timestamp = "at"
        case sender
        case text
    }

    public init(id: String, timestamp: String, sender: String, text: String? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.sender = sender
        self.text = text
    }
}

/// Serializable payload nested under the top-level `"error"` key.
public struct SmithErrorPayload: Codable, Sendable, Equatable {
    public let code: String
    public let message: String
    public let missingPermission: String?
    public let status: String?
    public let responsibleBundle: String?
    public let remediation: String?
    public let retrySafe: Bool
    public let hint: String?
    public let nextCommand: String?
    public let candidates: [SmithCandidate]?
    public let newMessages: [SmithErrorMessagePreview]?
    public private(set) var version: String?
    public private(set) var commit: String?

    /// Inline errors carry the failure details. Build info is reserved for fatal error output.
    public var withoutBuildInfo: Self {
        var payload = self
        payload.version = nil
        payload.commit = nil
        return payload
    }

    /// Populates build `version` and `commit` on top-level fatal error payloads when absent.
    public func withBuildInfo(version: String, commit: String) -> Self {
        var payload = self
        payload.version = payload.version ?? version
        payload.commit = payload.commit ?? commit
        return payload
    }

    public init(
        code: String,
        message: String,
        missingPermission: String? = nil,
        status: String? = nil,
        responsibleBundle: String? = nil,
        remediation: String? = nil,
        retrySafe: Bool = false,
        hint: String? = nil,
        nextCommand: String? = nil,
        candidates: [SmithCandidate]? = nil,
        newMessages: [SmithErrorMessagePreview]? = nil,
        version: String? = nil,
        commit: String? = nil
    ) {
        self.code = code
        self.message = message
        self.missingPermission = missingPermission
        self.status = status
        self.responsibleBundle = responsibleBundle
        self.remediation = remediation
        self.retrySafe = retrySafe
        self.hint = hint
        self.nextCommand = nextCommand
        self.candidates = candidates
        self.newMessages = newMessages
        self.version = version
        self.commit = commit
    }
}

/// Structured error carried across SmithCore and serialized on fatal CLI exits.
public struct SmithError: Error, LocalizedError, Sendable, Equatable {
    public let exitCode: SmithExitCode
    public let payload: SmithErrorPayload

    public var code: String { payload.code }
    public var message: String { payload.message }
    public var missingPermission: String? { payload.missingPermission }
    public var status: String? { payload.status }
    public var responsibleBundle: String? { payload.responsibleBundle }
    public var remediation: String? { payload.remediation }
    public var retrySafe: Bool { payload.retrySafe }
    public var hint: String? { payload.hint }
    public var nextCommand: String? { payload.nextCommand }
    public var candidates: [SmithCandidate]? { payload.candidates }
    public var newMessages: [SmithErrorMessagePreview]? { payload.newMessages }

    public init(exitCode: SmithExitCode, payload: SmithErrorPayload) {
        self.exitCode = exitCode
        self.payload = payload
    }

    public init(
        code: String,
        message: String,
        exitCode: SmithExitCode = .genericFailure,
        missingPermission: String? = nil,
        status: String? = nil,
        responsibleBundle: String? = nil,
        remediation: String? = nil,
        retrySafe: Bool = false,
        hint: String? = nil,
        nextCommand: String? = nil,
        candidates: [SmithCandidate]? = nil,
        newMessages: [SmithErrorMessagePreview]? = nil
    ) {
        self.exitCode = exitCode
        self.payload = SmithErrorPayload(
            code: code,
            message: message,
            missingPermission: missingPermission,
            status: status,
            responsibleBundle: responsibleBundle,
            remediation: remediation,
            retrySafe: retrySafe,
            hint: hint,
            nextCommand: nextCommand,
            candidates: candidates,
            newMessages: newMessages
        )
    }

    public var errorDescription: String? {
        payload.message
    }
}

/// Top-level JSON envelope for fatal command errors: `{"error": {...}}`.
public struct SmithErrorEnvelope: Codable, Sendable, Equatable {
    public let error: SmithErrorPayload

    public init(error: SmithErrorPayload) {
        self.error = error
    }

    public init(error: SmithError) {
        self.error = error.payload
    }
}

public extension SmithError {
    /// Decodes a child process or Permission Host `{error}` JSON envelope back into a typed `SmithError`.
    static func reported(stdout: Data, exitCode: Int32) -> SmithError? {
        guard let envelope = try? JSONDecoder().decode(SmithErrorEnvelope.self, from: stdout) else { return nil }
        return SmithError(
            exitCode: SmithExitCode(rawValue: exitCode) ?? .runtimeOrUncertainFailure,
            payload: envelope.error.withoutBuildInfo
        )
    }
}
