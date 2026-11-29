import Foundation

/// Candidate Contact Card or target returned when a query is ambiguous.
public struct GrannyCandidate: Codable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let handles: [String]

    public init(id: String, displayName: String, handles: [String] = []) {
        self.id = id
        self.displayName = displayName
        self.handles = handles
    }
}

/// Serializable payload nested under the top-level `"error"` key.
public struct GrannyErrorPayload: Codable, Sendable, Equatable {
    public let code: String
    public let message: String
    public let missingPermission: String?
    public let status: String?
    public let responsibleBundle: String?
    public let remediation: String?
    public let retrySafe: Bool
    public let hint: String?
    public let nextCommand: String?
    public let candidates: [GrannyCandidate]?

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
        candidates: [GrannyCandidate]? = nil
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
    }
}

/// Structured error carried across GrannyCore and serialized on fatal CLI exits.
public struct GrannyError: Error, LocalizedError, Sendable, Equatable {
    public let code: String
    public let message: String
    public let exitCode: GrannyExitCode
    public let missingPermission: String?
    public let status: String?
    public let responsibleBundle: String?
    public let remediation: String?
    public let retrySafe: Bool
    public let hint: String?
    public let nextCommand: String?
    public let candidates: [GrannyCandidate]?

    public init(
        code: String,
        message: String,
        exitCode: GrannyExitCode = .genericFailure,
        missingPermission: String? = nil,
        status: String? = nil,
        responsibleBundle: String? = nil,
        remediation: String? = nil,
        retrySafe: Bool = false,
        hint: String? = nil,
        nextCommand: String? = nil,
        candidates: [GrannyCandidate]? = nil
    ) {
        self.code = code
        self.message = message
        self.exitCode = exitCode
        self.missingPermission = missingPermission
        self.status = status
        self.responsibleBundle = responsibleBundle
        self.remediation = remediation
        self.retrySafe = retrySafe
        self.hint = hint
        self.nextCommand = nextCommand
        self.candidates = candidates
    }

    public var payload: GrannyErrorPayload {
        GrannyErrorPayload(
            code: code,
            message: message,
            missingPermission: missingPermission,
            status: status,
            responsibleBundle: responsibleBundle,
            remediation: remediation,
            retrySafe: retrySafe,
            hint: hint,
            nextCommand: nextCommand,
            candidates: candidates
        )
    }

    public var errorDescription: String? {
        message
    }
}

/// Top-level JSON envelope for fatal command errors: `{"error": {...}}`.
public struct GrannyErrorEnvelope: Codable, Sendable, Equatable {
    public let error: GrannyErrorPayload

    public init(error: GrannyErrorPayload) {
        self.error = error
    }

    public init(error: GrannyError) {
        self.error = error.payload
    }
}
