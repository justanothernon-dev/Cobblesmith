import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Maps CGeoServices Pruning Acceptance Lock")
struct MapsPruningAcceptanceLockTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("MCSM-05: MTA and Google files deleted, SmithProtobufWire kept, CGeoServices wired")
    func deletedTransitFilesProtobufRetainedAndBridgeFilesPresent() throws {
        let fileManager = FileManager.default
        let deletedFiles = [
            "Sources/CobbleMaps/MTAService.swift",
            "Sources/CobbleMaps/MTACacheStore.swift",
            "Sources/CobbleMaps/MinimalZIPReader.swift",
            "Sources/CobbleMaps/GoogleRoutesService.swift",
            "Sources/CobbleMaps/GTFSRTWireReader.swift",
            "Sources/CobbleMaps/LiveMapsHTTPTransport.swift",
            "Sources/CobbleMaps/MTAFeedCatalog.swift",
            "Sources/CobbleMaps/MapsEndpointAllowlist.swift",
            "Tests/CobbleMapsTests/MapsBinaryFixtures.swift",
            "Tests/CobbleMapsTests/MapsReviewRegressionTests.swift"
        ]
        for path in deletedFiles {
            #expect(!fileManager.fileExists(atPath: repoRoot.appendingPathComponent(path).path), "Delete \(path)")
        }

        let requiredFiles = [
            "Sources/SmithCore/SmithProtobufWire.swift",
            "Tests/SmithCoreTests/SmithProtobufWireTests.swift",
            "Sources/CGeoServices/include/CGeoServicesBridge.h",
            "Sources/CGeoServices/Internal/CGSSend.h",
            "Sources/CGeoServices/CGeoServicesBridge.m",
            "Tests/CobbleMapsTests/CGeoServicesSelectorVerifierTests.swift"
        ]
        for path in requiredFiles {
            #expect(fileManager.fileExists(atPath: repoRoot.appendingPathComponent(path).path), "Missing \(path)")
        }

        let packageSwift = try readText("Package.swift")
        #expect(packageSwift.contains("name: \"CGeoServices\""))
        #expect(packageSwift.contains("[\"SmithCore\", \"CGeoServices\"]"))
    }

    @Test("MCSM-06/09/10: Bridge runtime ABI, ARC init, ivar guards, and native MKMapItem contracts")
    func bridgeSafetyGuardsAndNativeMapItemContracts() throws {
        let sendHeader = try readText("Sources/CGeoServices/Internal/CGSSend.h")
        #expect(sendHeader.contains("method_copyReturnType"))
        #expect(sendHeader.contains("method_copyArgumentType"))
        #expect(sendHeader.contains("ns_consumed"))
        #expect(sendHeader.contains("ns_returns_retained"))

        let bridgeImpl = try readText("Sources/CGeoServices/CGeoServicesBridge.m")
        #expect(bridgeImpl.contains("ivar_getTypeEncoding"))
        #expect(bridgeImpl.contains("modeStringForTransitType"))
        #expect(bridgeImpl.contains("classifyRouteError"))
        #expect(bridgeImpl.contains("healthFromVerifier"))
        #expect(bridgeImpl.contains("transitListInstruction"))
        #expect(!bridgeImpl.contains("drivingWalkingListInstruction"))

        let mapsModels = try readText("Sources/CobbleMaps/MapsModels.swift")
        #expect(mapsModels.contains("struct MapResolvedTarget"))
        #expect(!mapsModels.contains("struct ResolvedMapItem"))
    }

    @Test("MCSM-05/07/09/10: CLI rejects removed maps mta/train/coord-station and doctor reports maps.transitBridge")
    func cliContractsAndPassiveDoctorTransitBridge() async throws {
        let bin = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("maps-lock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let rejectedCases: [[String]] = [
            ["maps", "mta", "arrivals", "--station", "Times Sq"],
            ["maps", "departures", "--station", "40.7527,-73.9772"],
            ["maps", "transit", "--origin", "40.75,-73.98", "--destination", "40.74,-73.99", "--modes", "train"],
            [
                "maps", "transit", "--origin", "40.75,-73.98", "--destination", "40.74,-73.99",
                "--depart-at", "2026-12-10T10:00:00Z", "--arrive-by", "2026-12-10T11:00:00Z"
            ]
        ]
        for args in rejectedCases {
            let result = try await TestCLI.runIsolated(bin, args, home: home.path)
            #expect(result.exitCode == 2, "Expected exit 2 for `cobble \(args.joined(separator: " "))`")
        }

        let doctor = try await TestCLI.runIsolated(bin, ["doctor", "--direct", "--view", "full"], home: home.path)
        #expect(doctor.exitCode == 0, "Doctor stderr: \(doctor.stderr)")
        let json = try JSONSerialization.jsonObject(with: Data(doctor.stdout.utf8)) as? [String: Any]
        let maps = json?["maps"] as? [String: Any]
        let bridge = maps?["transitBridge"] as? [String: Any]
        #expect(bridge?["departuresAvailable"] is Bool)
        #expect(bridge?["transitAvailable"] is Bool)
        #expect(bridge?["missingSelectors"] is [String])
    }

    private func readText(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }
}
