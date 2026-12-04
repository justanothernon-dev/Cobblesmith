import Foundation
import SmithCore

/// Outcome returned by a reply dispatch, including any `reportErrorMessage` captured from `PlatformAPI`.
public struct EngineReplyOutcome: Sendable, Equatable {
    public let confirmed: Bool
    public let messageId: String?
    public let linkedMessageId: String?
    public let reportedErrorMessage: String?

    public init(
        confirmed: Bool,
        messageId: String? = nil,
        linkedMessageId: String? = nil,
        reportedErrorMessage: String? = nil
    ) {
        self.confirmed = confirmed
        self.messageId = messageId
        self.linkedMessageId = linkedMessageId
        self.reportedErrorMessage = reportedErrorMessage
    }
}
