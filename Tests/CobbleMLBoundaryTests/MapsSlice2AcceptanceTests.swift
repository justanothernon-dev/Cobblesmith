import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CobbleMaps Slice 2 Acceptance (S-01 paid, S-06..S-09)")
struct MapsSlice2AcceptanceTests {
    private static let slice2Schemas: [[String]] = [
        ["maps", "mta", "arrivals"],
        ["maps", "mta", "alerts"],
        ["maps", "transit"]
    ]

    @Test("S-01 (maps:paid): maps:r exits 4 scope_denied on transit before reading key; maps:paid passes scope")
    func paidScopeTokenLadderOnTransit() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let tempRoot = Self.makeTempDirectory(prefix: "cbl-maps-s01-paid")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let home = tempRoot.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let badGrant = try await TestCLI.runIsolated(
            binary, ["scope", "create", "maps-bad", "--allow", "maps:rw"], home: home.path
        )
        #expect(badGrant.exitCode == SmithExitCode.usageError.rawValue)

        let readToken = try await Self.mintScopeToken(
            binary: binary, home: home.path, name: "maps-reader", allow: "maps:r"
        )
        let paidToken = try await Self.mintScopeToken(
            binary: binary, home: home.path, name: "maps-paid", allow: "maps:paid"
        )

        let transitArgs = [
            "maps", "transit",
            "--origin", "40.7484,-73.9857",
            "--destination", "40.6782,-73.9442"
        ]

        let denied = try await TestCLI.runIsolated(
            binary, transitArgs,
            home: home.path,
            environment: [
                ScopeToken.environmentKey: readToken,
                "GOOGLE_ROUTES_API_KEY": ""
            ]
        )
        #expect(denied.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect(denied.stderr.isEmpty)
        #expect(try Self.errorCode(from: denied.stdout) == "scope_denied")

        let authorizedMissingKey = try await TestCLI.runIsolated(
            binary, transitArgs,
            home: home.path,
            environment: [
                ScopeToken.environmentKey: paidToken,
                "GOOGLE_ROUTES_API_KEY": ""
            ]
        )
        #expect(authorizedMissingKey.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect(authorizedMissingKey.stderr.isEmpty)
        #expect(try Self.errorCode(from: authorizedMissingKey.stdout) == "missing_api_key")

        let hostSupportDir = home.appendingPathComponent("Library/Application Support/Cobblesmith", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: hostSupportDir.path))
    }

    @Test("S-06/S-08: MTA and transit CLI validation and zero API key leakage")
    func mtaAndTransitValidationAndZeroKeyLeakage() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let tempRoot = Self.makeTempDirectory(prefix: "cbl-maps-s08")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let home = tempRoot.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let sentinelKey = "cobble-sentinel-secret-key-999111"

        for item in Self.validationCases() {
            let run = try await TestCLI.runIsolated(
                binary, item.args,
                home: home.path,
                environment: ["GOOGLE_ROUTES_API_KEY": item.keyValue ?? sentinelKey]
            )
            #expect(run.exitCode == item.expectedExit, "Unexpected exit for \(item.args): \(run.stdout)")
            #expect(run.stderr.isEmpty, "Expected empty stderr for \(item.args)")
            #expect(
                try Self.errorCode(from: run.stdout) == item.expectedCode,
                "Unexpected code for \(item.args): \(run.stdout)"
            )
            #expect(!run.stdout.contains(sentinelKey))
            #expect(!run.stderr.contains(sentinelKey))
        }
    }

    @Test("S-09 (Slice 2): ADRs, shared SmithCore helpers, Shipped Skill, docs, and Slice 2 schemas")
    func adrsSharedHelpersSkillDocsAndSchemas() async throws {
        let root = TestCLI.repoRoot

        let adr15 = try String(
            contentsOf: root.appendingPathComponent("docs/adr/0015-outbound-network-and-env-keys-for-maps.md"),
            encoding: .utf8
        )
        #expect(adr15.contains("status: accepted"))
        #expect(adr15.contains("maps:paid"))
        #expect(adr15.contains("GOOGLE_ROUTES_API_KEY"))
        #expect(adr15.contains("api-endpoint.mta.info"))
        #expect(adr15.contains("routes.googleapis.com"))

        for adrFile in [
            "docs/adr/0001-domain-routes-and-module-layout.md",
            "docs/adr/0004-on-demand-permission-host-and-cli-contract.md",
            "docs/adr/0006-install-and-skill-delivery.md"
        ] {
            let text = try String(contentsOf: root.appendingPathComponent(adrFile), encoding: .utf8)
            #expect(text.contains("maps") || text.contains("CobbleMaps"), "Missing changelog update in \(adrFile)")
        }

        let fence = try String(
            contentsOf: root.appendingPathComponent("Sources/SmithCore/SmithContentFence.swift"),
            encoding: .utf8
        )
        #expect(fence.contains("public enum SmithContentFence"))
        let wire = try String(
            contentsOf: root.appendingPathComponent("Sources/SmithCore/SmithProtobufWire.swift"),
            encoding: .utf8
        )
        #expect(wire.contains("public struct SmithProtobufWireReader"))
        let mailFiles = try String(
            contentsOf: root.appendingPathComponent("Sources/CobbleMail/MailLocalFiles.swift"),
            encoding: .utf8
        )
        #expect(mailFiles.contains("SmithContentFence.wrap"))

        let skill = try String(contentsOf: root.appendingPathComponent("skills/maps/SKILL.md"), encoding: .utf8)
        #expect(skill.contains("cobble maps"))
        #expect(skill.contains("--wrap-untrusted"))
        #expect(skill.contains("GOOGLE_ROUTES_API_KEY"))
        #expect(skill.contains("maps:paid"))

        let agents = try String(contentsOf: root.appendingPathComponent("AGENTS.md"), encoding: .utf8)
        #expect(agents.contains("skills/maps/"))
        let readme = try String(contentsOf: root.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(readme.contains("maps"))
        let changelog = try String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
        #expect(changelog.contains("CobbleMaps") || changelog.contains("cobble maps"))

        let manifest = try String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)
        #expect(!manifest.contains(#".linkedFramework("Compression")"#))

        try await Self.verifySlice2Schemas()
    }
}

private extension MapsSlice2AcceptanceTests {
    struct ValidationCase {
        let args: [String]
        let expectedExit: Int32
        let expectedCode: String
        let keyValue: String?
    }

    static func validationCases() -> [ValidationCase] {
        [
            .init(
                args: ["maps", "mta", "arrivals", "--stop", "A27", "--system", "subway", "--direction", "inbound"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "usage_error",
                keyValue: nil
            ),
            .init(
                args: ["maps", "mta", "arrivals", "--stop", "102", "--system", "lirr", "--direction", "north"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "usage_error",
                keyValue: nil
            ),
            .init(
                args: ["maps", "mta", "arrivals", "--stop", "A27", "--limit", "100"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "usage_error",
                keyValue: nil
            ),
            .init(
                args: ["maps", "mta", "alerts", "--limit", "0"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "usage_error",
                keyValue: nil
            ),
            .init(
                args: ["maps", "transit", "--origin", "40.7484,-73.9857", "--destination", "40.6782,-73.9442"],
                expectedExit: SmithExitCode.permissionOrGuardBlocked.rawValue,
                expectedCode: "missing_api_key",
                keyValue: ""
            ),
            .init(
                args: ["maps", "transit", "--origin", "40.7484,-73.9857", "--destination", "40.6782,-73.9442",
                       "--depart-at", "2026-12-07T18:00:00Z", "--arrive-by", "2026-12-07T19:00:00Z"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "usage_error",
                keyValue: nil
            ),
            .init(
                args: ["maps", "transit", "--origin", "40.7484,-73.9857", "--destination", "40.6782,-73.9442",
                       "--modes", "teleport"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "usage_error",
                keyValue: nil
            )
        ]
    }

    static func verifySlice2Schemas() async throws {
        let binary = try await TestCLI.buildIfMissing()
        for command in slice2Schemas {
            let emitted = try await TestProcess.run(
                executable: binary, arguments: ["schema"] + command, standardInput: .nullDevice
            )
            #expect(emitted.exitCode == 0, "cobble schema \(command) failed: \(emitted.stdout)")
            let schema = try #require(
                try JSONSerialization.jsonObject(with: Data(emitted.stdout.utf8)) as? [String: Any]
            )
            #expect((schema["$schema"] as? String)?.contains("2020-12") == true)
        }

        let arrivalsSample = #"{"cacheAgeSeconds":4,"feedTimestamp":"2026-12-07T17:30:12Z","results":["#
            + #"{"arrivalTime":"2026-12-07T17:33:00Z","assignedTrack":"A4","direction":"north","#
            + #""minutesAway":3,"routeId":"A","stopId":"A27N","stopName":"42 St-Port Authority Bus Terminal","#
            + #""tripId":"105200_A..N03R"}]}"#
        let arrivalsViolations = try await JSONSchemaChecker.violations(
            response: arrivalsSample, command: ["maps", "mta", "arrivals"], view: .summary
        )
        #expect(arrivalsViolations.isEmpty, "MTA arrivals schema violations: \(arrivalsViolations)")

        let transitSample = #"{"provider":"google_routes_v2","results":["#
            + #"{"arrivalTime":"2026-12-07T18:04:00Z","departureTime":"2026-12-07T17:32:00Z","#
            + #""destination":{"coordinate":{"lat":40.6782,"lon":-73.9442}},"distanceMeters":9820,"#
            + #""durationSeconds":1920,"legs":[{"distanceMeters":240,"durationSeconds":180,"#
            + #""instruction":"Walk to 34 St-Penn Station","mode":"walk"},{"agency":"MTA New York City Transit","#
            + #""arrivalStop":"Nostrand Av","arrivalTime":"2026-12-07T18:00:00Z","#
            + #""departureStop":"34 St-Penn Station","departureTime":"2026-12-07T17:37:00Z","#
            + #""headsign":"Far Rockaway-Mott Av","line":"A","mode":"subway","stopCount":8}],"#
            + #""origin":{"coordinate":{"lat":40.7484,"lon":-73.9857}}}]}"#
        let transitViolations = try await JSONSchemaChecker.violations(
            response: transitSample, command: ["maps", "transit"], view: .summary
        )
        #expect(transitViolations.isEmpty, "Transit schema violations: \(transitViolations)")
    }

    static func makeTempDirectory(prefix: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func mintScopeToken(
        binary: URL, home: String, name: String, allow: String
    ) async throws -> String {
        let run = try await TestCLI.runIsolated(
            binary, ["scope", "create", name, "--allow", allow], home: home
        )
        #expect(run.exitCode == 0, "scope create \(allow) failed: \(run.stdout)")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(run.stdout.utf8)) as? [String: Any])
        let results = try #require(json["results"] as? [[String: Any]])
        return try #require(results.first?["token"] as? String)
    }

    static func errorCode(from stdout: String) throws -> String {
        let json = try #require(try JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any])
        let payload = try #require(json["error"] as? [String: Any])
        return try #require(payload["code"] as? String)
    }
}
