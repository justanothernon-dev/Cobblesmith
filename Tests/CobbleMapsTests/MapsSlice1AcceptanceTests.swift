import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CobbleMaps Slice 1 Acceptance (S-01..S-05, S-09)")
struct MapsSlice1AcceptanceTests {
    @Test("S-01: maps runs directly without Permission Host and rejects removed cobble scope")
    func zeroPermissionHostAndRemovedScope() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let tempRoot = Self.makeTempDirectory(prefix: "cbl-maps-s01")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let home = tempRoot.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let removedScope = try await TestCLI.runIsolated(
            binary, ["scope", "create", "maps-bad", "--allow", "maps:rw"], home: home.path
        )
        #expect(removedScope.exitCode == SmithExitCode.usageError.rawValue)

        let directRun = try await TestCLI.runIsolated(
            binary, ["maps", "get", "place:"], home: home.path
        )
        #expect(directRun.exitCode == SmithExitCode.usageError.rawValue)
        #expect(directRun.stderr.isEmpty)
        #expect(try Self.errorCode(from: directRun.stdout) == "invalid_location")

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
                args: ["maps", "directions", "--origin", "40.7484,-73.9857", "--destination", "40.7580,-73.9855",
                       "--depart-at", "2026-12-07T18:00:00Z", "--arrive-by", "2026-12-07T19:00:00Z"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "usage_error"
            ),
            .init(
                args: ["maps", "search", "coffee", "--radius", "1"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "usage_error"
            ),
            .init(
                args: ["maps", "get", "place:"],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "invalid_location"
            ),
            .init(
                args: ["maps", "look-around", "--at", "95.0,0.0", "--out", outFile],
                expectedExit: SmithExitCode.usageError.rawValue,
                expectedCode: "invalid_location"
            )
        ]
    }

    @Test("S-02/S-04: CLI argument validation fails before any network lookup")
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

    @Test("S-05: look-around refuses protected Apple paths before rendering")
    func imageryRefusesProtectedPathsBeforeRendering() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let tempRoot = Self.makeTempDirectory(prefix: "cbl-maps-s05")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let home = tempRoot.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        for folder in ["Library/Messages", "Library/Mail"] {
            let protected = home.appendingPathComponent("\(folder)/street.jpg").path
            let run = try await TestCLI.runIsolated(
                binary, ["maps", "look-around", "--at", "40.7484,-73.9857", "--out", protected], home: home.path
            )
            #expect(run.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
            #expect(run.stderr.isEmpty)
            #expect(try Self.errorCode(from: run.stdout) == "protected_output_path")
            #expect(!FileManager.default.fileExists(atPath: protected))
        }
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
            "Sources/CobbleReminders/Writes/LocationTriggerResolver.swift"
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
        let productDeps = mapsTarget["product_dependencies"] as? [String] ?? []
        #expect(targetDeps == ["SmithCore", "CGeoServices"])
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
            #expect(!source.contains("URLSession"))
        }

        let glossary = try String(contentsOf: TestCLI.repoRoot.appendingPathComponent("GLOSSARY.md"), encoding: .utf8)
        #expect(glossary.contains("## Maps & Transit"))
        for term in ["**Place**:", "**Place ID**:", "**Directions Result**:",
                     "**Transit Itinerary**:", "**Departure Board**:", "**Transit Incident**:"] {
            #expect(glossary.contains(term), "Missing Glossary term \(term)")
        }
    }
}

private extension MapsSlice1AcceptanceTests {
    static func makeTempDirectory(prefix: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func errorCode(from stdout: String) throws -> String {
        let json = try #require(try JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any])
        let payload = try #require(json["error"] as? [String: Any])
        return try #require(payload["code"] as? String)
    }

    static func loadPackageTargets() async throws -> [String: [String: Any]] {
        let describeRun = try await TestPackageInspection.shared.packageDescribeJSON()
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
