import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CobbleMaps Slice 1 Acceptance (S-01..S-05, S-09)")
struct MapsSlice1AcceptanceTests {
    private static let slice1Schemas: [[String]] = [
        ["maps", "search"],
        ["maps", "place"],
        ["maps", "geocode"],
        ["maps", "reverse"],
        ["maps", "directions"],
        ["maps", "eta"],
        ["maps", "snapshot"],
        ["maps", "look-around"]
    ]

    @Test("S-01: maps:r Scope Token authorizes maps commands without Permission Host; missing maps scope exits 4")
    func scopeTokenLadderAndZeroPermissionHost() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let tempRoot = Self.makeTempDirectory(prefix: "cbl-maps-s01")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let home = tempRoot.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let badGrant = try await TestCLI.runIsolated(
            binary, ["scope", "create", "maps-bad", "--allow", "maps:rw"], home: home.path
        )
        #expect(badGrant.exitCode == SmithExitCode.usageError.rawValue)

        let mapsToken = try await Self.mintScopeToken(
            binary: binary, home: home.path, name: "maps-reader", allow: "maps:r"
        )
        let contactsToken = try await Self.mintScopeToken(
            binary: binary, home: home.path, name: "contacts-only", allow: "contacts:r"
        )

        let denied = try await TestCLI.runIsolated(
            binary, ["maps", "search", "Bryant Park"],
            home: home.path, environment: [ScopeToken.environmentKey: contactsToken]
        )
        #expect(denied.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect(denied.stderr.isEmpty)
        #expect(try Self.errorCode(from: denied.stdout) == "scope_denied")

        let authorized = try await TestCLI.runIsolated(
            binary,
            [
                "maps", "directions",
                "--origin", "40.7484,-73.9857",
                "--destination", "40.7580,-73.9855",
                "--mode", "transit"
            ],
            home: home.path, environment: [ScopeToken.environmentKey: mapsToken]
        )
        #expect(authorized.exitCode == SmithExitCode.usageError.rawValue)
        #expect(authorized.stderr.isEmpty)
        #expect(try Self.errorCode(from: authorized.stdout) == "transit_steps_unavailable")

        let hostSupportDir = home.appendingPathComponent("Library/Application Support/Cobblesmith", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: hostSupportDir.path))
    }

    private struct ValidationCase {
        let args: [String]
        let expectedExit: Int32
        let expectedCode: String
    }

    private static func validationCases(outFile: String) -> [ValidationCase] {
        [
            .init(
                args: ["maps", "directions", "--origin", "40.7484,-73.9857",
                       "--destination", "40.7580,-73.9855", "--mode", "transit"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "transit_steps_unavailable"
            ),
            .init(
                args: ["maps", "directions", "--origin", "40.7484,-73.9857", "--destination", "40.7580,-73.9855",
                       "--depart-at", "2026-12-07T18:00:00Z", "--arrive-by", "2026-12-07T19:00:00Z"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "usage_error"
            ),
            .init(
                args: ["maps", "eta", "--origin", "40.7484,-73.9857", "--destination", "40.7580,-73.9855",
                       "--depart-at", "2026-12-07T18:00:00Z", "--arrive-by", "2026-12-07T19:00:00Z"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "usage_error"
            ),
            .init(
                args: ["maps", "search", "coffee", "--radius", "500"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "usage_error"
            ),
            .init(
                args: ["maps", "reverse", "95.0,0.0"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "invalid_location"
            ),
            .init(
                args: ["maps", "place", "place:"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "invalid_location"
            ),
            .init(
                args: ["maps", "snapshot", "--center", "40.7484,-73.9857", "--out", outFile, "--width", "64"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "usage_error"
            ),
            .init(
                args: ["maps", "snapshot", "--center", "40.7484,-73.9857", "--out", outFile, "--scale", "3"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "usage_error"
            ),
            .init(
                args: ["maps", "look-around", "--at", "40.7484,-73.9857", "--out", outFile, "--height", "4096"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "usage_error"
            )
        ]
    }

    @Test("S-02/S-04: CLI argument validation and fail-closed transit directions refusal")
    func cliValidationAndTransitRefusal() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let tempRoot = Self.makeTempDirectory(prefix: "cbl-maps-s04")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let home = tempRoot.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let outFile = tempRoot.appendingPathComponent("out.jpg").path

        for item in Self.validationCases(outFile: outFile) {
            let run = try await TestCLI.runIsolated(binary, item.args, home: home.path)
            #expect(run.exitCode == item.expectedExit, "Unexpected exit for \(item.args): \(run.stdout)")
            #expect(run.stderr.isEmpty, "Expected empty stderr for \(item.args)")
            #expect(
                try Self.errorCode(from: run.stdout) == item.expectedCode,
                "Unexpected code for \(item.args): \(run.stdout)"
            )
        }
    }

    @Test("S-05: snapshot and look-around refuse protected Apple paths before rendering")
    func imageryRefusesProtectedPathsBeforeRendering() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let tempRoot = Self.makeTempDirectory(prefix: "cbl-maps-s05")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let home = tempRoot.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let protectedMap = home.appendingPathComponent("Library/Messages/map.jpg").path
        let snapshotRun = try await TestCLI.runIsolated(
            binary, ["maps", "snapshot", "--center", "40.7484,-73.9857", "--out", protectedMap],
            home: home.path
        )
        #expect(snapshotRun.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect(snapshotRun.stderr.isEmpty)
        #expect(try Self.errorCode(from: snapshotRun.stdout) == "protected_output_path")
        #expect(!FileManager.default.fileExists(atPath: protectedMap))

        let protectedLookAround = home.appendingPathComponent("Library/Mail/street.jpg").path
        let lookAroundRun = try await TestCLI.runIsolated(
            binary, ["maps", "look-around", "--at", "40.7484,-73.9857", "--out", protectedLookAround],
            home: home.path
        )
        #expect(lookAroundRun.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect(lookAroundRun.stderr.isEmpty)
        #expect(try Self.errorCode(from: lookAroundRun.stdout) == "protected_output_path")
        #expect(!FileManager.default.fileExists(atPath: protectedLookAround))
    }

    @Test("S-03: AsyncTimeout moved to SmithCore and CobbleReminders removed CLGeocoder")
    func remindersMigrationAndAsyncTimeoutPromotion() throws {
        let root = TestCLI.repoRoot
        let oldTimeout = root.appendingPathComponent("Sources/CobbleReminders/Writes/Public/AsyncTimeout.swift")
        let newTimeout = root.appendingPathComponent("Sources/SmithCore/AsyncTimeout.swift")
        #expect(!FileManager.default.fileExists(atPath: oldTimeout.path))
        #expect(FileManager.default.fileExists(atPath: newTimeout.path))

        let timeoutSource = try String(contentsOf: newTimeout, encoding: .utf8)
        #expect(timeoutSource.contains("public enum AsyncTimeout"))
        #expect(timeoutSource.contains("remindctl"))
        #expect(timeoutSource.contains("onCancel"))

        let resolverURL = root.appendingPathComponent(
            "Sources/CobbleReminders/Writes/Public/LocationTriggerResolver.swift"
        )
        let resolverSource = try String(contentsOf: resolverURL, encoding: .utf8)
        #expect(!resolverSource.contains("CLGeocoder"))
        #expect(!resolverSource.contains("CLPlacemark"))
        #expect(!resolverSource.contains("cancelGeocode"))
        #expect(resolverSource.contains("MKGeocodingRequest"))
        #expect(resolverSource.contains("isStreetLevel"))
    }

    @Test("S-09 (Slice 1): Target graph, zero-identity isolation, Glossary, and 8 Draft 2020-12 schemas")
    func targetBoundariesGlossaryAndSlice1Schemas() async throws {
        let targets = try await Self.loadPackageTargets()
        let mapsTarget = try #require(targets["CobbleMaps"], "Missing CobbleMaps target")
        let targetDeps = mapsTarget["target_dependencies"] as? [String] ?? []
        let productDeps = (mapsTarget["product_dependencies"] as? [String] ?? [])
            .filter { $0 != "SwiftLintBuildToolPlugin" }
        #expect(targetDeps == ["SmithCore"])
        #expect(productDeps.isEmpty)
        #expect(targets["CobbleMapsTests"] != nil)

        let cobbleTarget = try #require(targets["cobble"])
        let cobbleDeps = cobbleTarget["target_dependencies"] as? [String] ?? []
        #expect(cobbleDeps.contains("CobbleMaps"))

        let mapsDir = TestCLI.repoRoot.appendingPathComponent("Sources/CobbleMaps", isDirectory: true)
        for file in try Self.swiftFiles(in: mapsDir) {
            let source = try String(contentsOf: file, encoding: .utf8)
            #expect(!source.contains("import SmithIdentity"))
            #expect(!source.contains("import PhoneNumberKit"))
            #expect(!source.contains("import GeoToolbox"))
            #expect(!source.contains("CLLocationManager"))
        }

        let glossary = try String(contentsOf: TestCLI.repoRoot.appendingPathComponent("GLOSSARY.md"), encoding: .utf8)
        #expect(glossary.contains("## Maps & Transit"))
        for term in ["**Place**:", "**Place ID**:", "**Directions Result**:",
                     "**Transit Itinerary**:", "**Transit Feed**:"] {
            #expect(glossary.contains(term), "Missing Glossary term \(term)")
        }

        let binary = try await TestCLI.buildIfMissing()
        for command in Self.slice1Schemas {
            let emitted = try await TestProcess.run(
                executable: binary, arguments: ["schema"] + command, standardInput: .nullDevice
            )
            #expect(emitted.exitCode == 0, "cobble schema \(command) failed: \(emitted.stdout)")
            let schema = try #require(
                try JSONSerialization.jsonObject(with: Data(emitted.stdout.utf8)) as? [String: Any]
            )
            #expect((schema["$schema"] as? String)?.contains("2020-12") == true)
        }

        let searchSample = #"{"results":[{"category":"cafe","cityWithContext":"New York, NY","#
            + #""coordinate":{"lat":40.749102,"lon":-73.986411},"distanceMeters":98,"#
            + #""id":"I7B12FA349C102E4A","name":"Sample Coffee Roasters","#
            + #""shortAddress":"12 W 34th St, New York"}]}"#
        let violations = try await JSONSchemaChecker.violations(
            response: searchSample, command: ["maps", "search"], view: .summary
        )
        #expect(violations.isEmpty, "Schema violations: \(violations)")
    }
}

private extension MapsSlice1AcceptanceTests {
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

    static func loadPackageTargets() async throws -> [String: [String: Any]] {
        let describeRun = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "package", "describe", "--type", "json"],
            workingDirectory: TestCLI.repoRoot,
            timeout: .seconds(120)
        )
        #expect(describeRun.exitCode == 0)
        let json = try #require(
            try JSONSerialization.jsonObject(with: Data(describeRun.stdout.utf8)) as? [String: Any]
        )
        let targets = try #require(json["targets"] as? [[String: Any]])
        return Dictionary(uniqueKeysWithValues: targets.compactMap { target in
            guard let name = target["name"] as? String else { return nil }
            return (name, target)
        })
    }

    static func swiftFiles(in directory: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        var found: [URL] = []
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            if url.pathExtension == "swift" { found.append(url) }
        }
        return found
    }
}
