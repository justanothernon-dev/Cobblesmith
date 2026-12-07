import ArgumentParser
import CobbleMail
import Foundation
import SmithCore

struct MailCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mail", abstract: "Read local Apple Mail.",
        subcommands: [MailAccountsCommand.self, MailboxesCommand.self, MailSearchCommand.self,
                      MailThreadsCommand.self, MailDraftsCommand.self, MailGetCommand.self,
                      MailReadBodiesCommand.self, MailThreadCommand.self, MailAttachmentsCommand.self,
                      MailIndexCommand.self])
}

struct MailSelection: ParsableArguments {
    @Option(help: "Mail Account alias.") var account: String?
    @Flag(help: "Include all permitted Mail Accounts.") var allAccounts = false
}

struct MailListLimit: ParsableArguments {
    @Option(help: "Maximum results to return (default: \(MailOperation.defaultListLimit)).")
    var limit = MailOperation.defaultListLimit
    @Flag(help: "Return all matches without a limit.") var all = false

    var resolved: Int? { all ? nil : limit }

    func validate() throws {
        guard limit > 0 else { throw ValidationError("Pass a positive --limit.") }
    }
}

extension CommandRoute {
    /// A Mail read, served only inside the Permission Host. `resolving` lets a command settle its operation
    /// against the caller's working directory once it runs there.
    static func mailRead(
        _ selection: MailSelection, _ operation: MailOperation, view: OutputView? = nil,
        resolving: ((WarmHostInvocation) throws -> MailOperation)? = nil
    ) -> CommandRoute {
        var route = CommandRoute.host { _, _, host in
            guard let host else { throw SmithError.directNotAllowed(domainId: "mail") }
            let reader = MailReader(config: host.context.config, rule: host.context.scopeRule,
                                    resolver: host.contactResolver)
            let result = try reader.read(try resolving?(host) ?? operation, account: selection.account,
                                         allAccounts: selection.allAccounts, view: view)
            return try result.render()
        }
        route.scopeAccount = selection.account ?? operation.queryAccount
        route.allowsAccountScopedEnumeration = true
        return route
    }

    /// A command on the local full-body search index. It reads Mail and writes only Cobblesmith's own index;
    /// updates queue on Mail's Write Lane so two never rebuild the index at once.
    static func mailIndex(_ operation: MailBodyIndexOperation) -> CommandRoute {
        var route = CommandRoute.host { _, _, host in
            guard let host else { throw SmithError.directNotAllowed(domainId: "mail") }
            let service = MailBodyIndexService(config: host.context.config, rule: host.context.scopeRule)
            return try SmithRenderer.renderSingleton(service.run(operation))
        }
        route.scopeLevel = "r"
        route.lane = { _ in operation == .status ? .concurrent : .serializedWrite(domain: "mail") }
        route.allowsAccountScopedEnumeration = true
        return route
    }
}

struct MailAccountsCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "accounts", abstract: "List permitted Mail Accounts.")
    static let defaultView: OutputView = .summary
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    var route: CommandRoute {
        .mailRead(selection, operation, view: viewOptions.view ?? Self.defaultView)
    }
    @OptionGroup var selection: MailSelection
    var operation: MailOperation { .accounts }
}

struct MailboxesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "mailboxes", abstract: "Inspect Mailboxes.",
                                                   subcommands: [List.self, Get.self], defaultSubcommand: List.self)
    struct List: CobbleCommand {
        static let defaultView: OutputView = .summary
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        var route: CommandRoute {
            .mailRead(selection, operation, view: viewOptions.view ?? Self.defaultView)
        }
        @OptionGroup var selection: MailSelection
        var operation: MailOperation { .mailboxes(path: nil) }
    }
    struct Get: CobbleCommand {
        static let defaultView: OutputView = .full
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        var route: CommandRoute {
            .mailRead(selection, operation, view: viewOptions.view ?? Self.defaultView)
        }
        @OptionGroup var selection: MailSelection
        @Argument(help: "Mailbox path.") var mailbox: String
        var operation: MailOperation { .mailboxes(path: mailbox) }
    }
}

struct MailSearchCommand: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "search", abstract: "Search Emails by operators, body keywords and quoted phrases.")
    static let defaultView: OutputView = .summary
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    var route: CommandRoute {
        .mailRead(selection, operation, view: viewOptions.view ?? Self.defaultView)
    }
    @OptionGroup var selection: MailSelection
    @OptionGroup var listLimit: MailListLimit
    @Argument(help: "Mail search operators, body keywords and \"quoted phrases\". Use -- before -in:trash.")
    var query: [String]
    var operation: MailOperation { .search(query, limit: listLimit.resolved) }
}

struct MailThreadsCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "threads", abstract: "List Email Threads.")
    static let defaultView: OutputView = .summary
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    var route: CommandRoute {
        .mailRead(selection, operation, view: viewOptions.view ?? Self.defaultView)
    }
    @OptionGroup var selection: MailSelection
    @OptionGroup var listLimit: MailListLimit
    var operation: MailOperation { .threads(limit: listLimit.resolved) }
}

struct MailDraftsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "drafts", abstract: "Inspect Drafts.",
                                                   subcommands: [List.self, Get.self])
    struct List: CobbleCommand {
        static let defaultView: OutputView = .summary
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        var route: CommandRoute {
            .mailRead(selection, operation, view: viewOptions.view ?? Self.defaultView)
        }
        @OptionGroup var selection: MailSelection
        var operation: MailOperation { .drafts }
    }

    struct Get: CobbleCommand {
        static let defaultView: OutputView = .full
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        var route: CommandRoute {
            .mailRead(selection, operation, view: viewOptions.view ?? Self.defaultView)
        }
        @OptionGroup var selection: MailSelection
        @Argument(help: "Draft Email ID or Message-ID.") var draftId: String
        @Flag(help: "Fence the untrusted Email body.") var wrapUntrusted = false
        var operation: MailOperation { .draft(draftId, wrap: wrapUntrusted) }
    }
}

struct MailGetCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "Read one local Email body.")
    static let defaultView: OutputView = .full
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    var route: CommandRoute {
        .mailRead(selection, operation, view: viewOptions.view ?? Self.defaultView)
    }
    @OptionGroup var selection: MailSelection
    @Argument(help: "Email ID or Message-ID.") var emailId: String
    @Flag(help: "Fence the untrusted Email body.") var wrapUntrusted = false
    var operation: MailOperation { .get(emailId, wrap: wrapUntrusted) }
}

struct MailReadBodiesCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "read",
                                                   abstract: "Search and read local Email bodies.")
    static let defaultView: OutputView = .full
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    var route: CommandRoute {
        .mailRead(selection, operation, view: viewOptions.view ?? Self.defaultView)
    }
    @OptionGroup var selection: MailSelection
    @Argument(help: "Mail search operators. Use -- before -in:trash.") var query: [String] = []
    @Option(help: "Comma-separated Email IDs to read in one batch.") var ids: String?
    @Flag(help: "Fence untrusted Email bodies.") var wrapUntrusted = false
    @Option(help: "Maximum number of Emails to return.") var limit = 20

    func validate() throws {
        if ids != nil, !query.isEmpty {
            throw ValidationError("Pass either --ids or search operators, not both.")
        }
    }

    var operation: MailOperation {
        if let ids {
            let parsed = ids.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return .readIDs(parsed, wrap: wrapUntrusted)
        }
        return .read(query, limit: limit, wrap: wrapUntrusted)
    }
}

struct MailThreadCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "thread", abstract: "Read an Email Thread.")
    static let defaultView: OutputView = .full
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    var route: CommandRoute {
        .mailRead(selection, operation, view: viewOptions.view ?? Self.defaultView)
    }
    @OptionGroup var selection: MailSelection
    @Argument(help: "Email Thread ID from `cobble mail threads` (numeric conversation ID or `email:<rowID>`).")
    var threadId: String
    @Flag(help: "Fence untrusted Email bodies.") var wrapUntrusted = false
    var operation: MailOperation { .thread(threadId, wrap: wrapUntrusted) }
}

struct MailAttachmentsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "attachments", abstract: "Export local attachments.",
                                                   subcommands: [Save.self])
    struct Save: CobbleCommand {
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .mailRead(selection, operation, resolving: operation(host:)) }
        @OptionGroup var selection: MailSelection
        @Argument(help: "Email ID or Message-ID.") var emailId: String
        @Option(help: "Output file path.") var out: String
        @Option(help: "Attachment filename.") var name: String?
        @Option(help: "Attachment part ID.") var part: String?
        var operation: MailOperation { export(to: out) }

        func operation(host: WarmHostInvocation) throws -> MailOperation {
            guard !out.isEmpty, !out.hasSuffix("/"), !out.contains("\0"),
                  !out.split(separator: "/").contains("..") else {
                throw SmithError(code: "unsafe_attachment_destination", message: "Pass a direct output file path.",
                                 exitCode: .usageError)
            }
            return export(to: WarmHostInvocation.resolvePath(out, host: host))
        }

        private func export(to path: String) -> MailOperation {
            .saveAttachment(MailAttachmentRequest(emailID: emailId, output: path, name: name, part: part))
        }
    }
}

struct MailIndexCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "index", abstract: "Manage the local full-body search index.",
        subcommands: [Status.self, Sync.self, Rebuild.self])

    struct Status: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Report the index without opening the Keychain.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .mailIndex(.status) }
    }

    struct Sync: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Index new and newly downloaded Email bodies.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .mailIndex(.sync) }
    }

    struct Rebuild: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Delete the index and build it again.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .mailIndex(.rebuild) }
    }
}
