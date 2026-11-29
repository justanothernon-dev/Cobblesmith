import Foundation
import GrannyCore

/// Orchestrates Wave C write verbs (`reply`, `react`, `unreact`, `edit`, `undo-send`,
/// `mark-read`, `mark-unread`, `mute`, `unmute`, `notify-anyway`) and SIP-on non-goal guards.
public struct MessagesAdvancedWriteService: Sendable {
    private let writeEngine: any MessagesAdvancedWriteEngine
    private let readEngine: any MessagesReadEngine
    private let contactResolver: ContactResolver
    private let runtime: any WriteHostRuntime
    private let config: GrannyConfig

    public init(
        writeEngine: any MessagesAdvancedWriteEngine,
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

    public static func unsupportedSIPOnError(feature: String) -> GrannyError {
        GrannyError(
            code: "unsupported_sip_on",
            message: "\(feature) is not supported with System Integrity Protection enabled.",
            exitCode: .usageError,
            retrySafe: false,
            hint: "GrannySwift keeps System Integrity Protection enabled; perform this action manually in Messages."
        )
    }

    public func reply(_ options: MessagesReplyOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        _ = (options, writeEngine, readEngine, contactResolver, runtime, config)
        throw Self.unimplemented("reply")
    }

    public func react(_ options: MessagesReactionOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        _ = options
        throw Self.unimplemented("react")
    }

    public func unreact(_ options: MessagesReactionOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        _ = options
        throw Self.unimplemented("unreact")
    }

    public func edit(_ options: MessagesEditOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        _ = options
        throw Self.unimplemented("edit")
    }

    public func undoSend(_ options: MessagesUndoSendOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        _ = options
        throw Self.unimplemented("undo-send")
    }

    public func markRead(_ options: MessagesBatchTargetOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        _ = options
        throw Self.unimplemented("mark-read")
    }

    public func markUnread(
        _ options: MessagesBatchTargetOptions
    ) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        _ = options
        throw Self.unimplemented("mark-unread")
    }

    public func mute(_ options: MessagesBatchTargetOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        _ = options
        throw Self.unimplemented("mute")
    }

    public func unmute(_ options: MessagesBatchTargetOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        _ = options
        throw Self.unimplemented("unmute")
    }

    public func notifyAnyway(
        _ options: MessagesNotifyAnywayOptions
    ) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        _ = options
        throw Self.unimplemented("notify-anyway")
    }

    private static func unimplemented(_ name: String) -> GrannyError {
        GrannyError(
            code: "not_implemented",
            message: "MessagesAdvancedWriteService.\(name) is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
