@testable import cobble
import SmithCore
import Testing

@Suite("Built-In Domain AllowDirect and Parsed CommandRoute Assignment")
struct CommandRouteDomainPinningTests {
    @Test("All 11 built-in domains pin exact allowDirect values with fail-closed default")
    func builtInDomainsPinAllowDirectMatrix() throws {
        let registry = DomainRegistry()
        Cobble.registerBuiltInDomains(in: registry)

        let directCapable: Set<String> = [
            "calendar", "contacts", "reminders", "photos", "maps", "memos"
        ]
        let hostOnly: Set<String> = [
            "calls", "voicemail", "notes", "screen", "messages"
        ]

        let registered = registry.allDescriptors()
        #expect(Set(registered.map(\.id)) == directCapable.union(hostOnly))
        for descriptor in registered {
            if directCapable.contains(descriptor.id) {
                #expect(descriptor.allowDirect == true, "Expected allowDirect == true for \(descriptor.id)")
            } else {
                #expect(descriptor.allowDirect == false, "Expected allowDirect == false for \(descriptor.id)")
            }
        }
    }

    private struct RouteDomainCase {
        let args: [String]
        let expectedDomain: String?
        let allowDirect: Bool?
    }

    @Test("Parsed CLI routes populate CommandRoute.domain on streaming, classify, transcribe, and host-only leaves")
    func parsedRoutesPopulateDomainAcrossStreamingAndHostOnlyLeaves() throws {
        let cases: [RouteDomainCase] = [
            .init(args: ["messages", "watch"], expectedDomain: "messages", allowDirect: false),
            .init(args: ["classify", "--schema", "noul", "--question", "Receipt?", "--photo-id", "ABC"],
                  expectedDomain: "photos", allowDirect: true),
            .init(args: ["classify", "--schema", "noul", "--text", "hello"], expectedDomain: nil, allowDirect: nil),
            .init(args: ["transcribe", "--voicemail", "11111111-2222-4333-8444-555555555555"],
                  expectedDomain: "voicemail", allowDirect: false),
            .init(args: ["transcribe", "--memo", "42"], expectedDomain: "memos", allowDirect: true),
            .init(args: ["notes", "list"], expectedDomain: "notes", allowDirect: false),
            .init(args: ["phone", "calls", "list"], expectedDomain: "calls", allowDirect: false),
            .init(args: ["phone", "voicemail", "list"], expectedDomain: "voicemail", allowDirect: false),
            .init(args: ["screen", "windows"], expectedDomain: "screen", allowDirect: false),
            .init(args: ["screen", "buffer"], expectedDomain: "screen", allowDirect: false),
            .init(args: ["screen", "buffer", "status"], expectedDomain: "screen", allowDirect: false),
            .init(args: ["calendar", "calendars"], expectedDomain: "calendar", allowDirect: true),
            .init(args: ["contacts", "list", "--query", "Alex"], expectedDomain: "contacts", allowDirect: true),
            .init(args: ["reminders", "sidebar"], expectedDomain: "reminders", allowDirect: true),
            .init(args: ["photos", "album", "list"], expectedDomain: "photos", allowDirect: true),
            .init(args: ["maps", "search", "coffee"], expectedDomain: "maps", allowDirect: true),
            .init(args: ["memos", "list"], expectedDomain: "memos", allowDirect: true)
        ]

        for entry in cases {
            let parsed = try Cobble.parseAsRoot(entry.args)
            let command = try #require(parsed as? any CobbleCommand, "Expected CobbleCommand for \(entry.args)")
            #expect(
                command.route.domain?.id == entry.expectedDomain,
                "Unexpected domain for \(entry.args): \(String(describing: command.route.domain?.id))"
            )
            #expect(command.route.domain?.allowDirect == entry.allowDirect)
        }
    }

    @Test("CommandRoutingPolicy refuses --direct on host-only parsed commands even when config.direct is true")
    func routingPolicyRefusesDirectOnHostOnlyParsedCommands() throws {
        let hostOnlyArgs: [[String]] = [
            ["notes", "list", "--direct"],
            ["phone", "calls", "list", "--direct"],
            ["phone", "voicemail", "list", "--direct"],
            ["screen", "windows", "--direct"],
            ["transcribe", "--voicemail", "11111111-2222-4333-8444-555555555555", "--direct"]
        ]
        let directConfig = SmithConfig(direct: true)
        for args in hostOnlyArgs {
            let command = try #require(try Cobble.parseAsRoot(args) as? any CobbleCommand)
            let err = #expect(throws: SmithError.self) {
                _ = try CommandRoutingPolicy.shouldRunDirect(command, config: directConfig)
            }
            #expect(err?.code == "direct_not_allowed")
            #expect(err?.exitCode == .permissionOrGuardBlocked)
        }
    }
}
