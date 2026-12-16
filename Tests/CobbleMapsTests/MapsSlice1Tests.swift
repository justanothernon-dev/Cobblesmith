@testable import CobbleMaps
import Foundation
import ImageIO
import MapKit
import SmithCore
import SmithTestSupport
import Testing
import UniformTypeIdentifiers

@Suite("Native Maps service")
struct MapsSlice1Tests {
    @Test("Location arguments distinguish coordinates, identifiers and address queries")
    func parseLocations() throws {
        #expect(try MapLocationSpec.parse(" -90, 180 ", flagName: "at") == .coordinate(.init(lat: -90, lon: 180)))
        #expect(try MapLocationSpec.parse("place:example", flagName: "at") == .placeID("example"))
        #expect(try MapLocationSpec.parse("1 Sample St, Example", flagName: "at") == .query("1 Sample St, Example"))
        #expect(try MapLocationSpec.parse("Example City, 12345", flagName: "at") == .query("Example City, 12345"))
        for raw in ["", "place: ", "90.1,0", "0,-181", "nan,0", "0,inf", "2,", "1,abc", "1,2,3"] {
            #expect {
                _ = try MapLocationSpec.parse(raw, flagName: "at")
            } throws: { ($0 as? SmithError)?.code == "invalid_location" }
        }
    }

    @Test("An unmatched address falls back once and routes echo their resolved endpoints")
    func routeResolution() async throws {
        let backend = FakeMapKitBackend()
        let service = MapsService(backend: backend)
        let route = try #require(try await service.directions(
            origin: "Sample Cafe", destination: "1,2", options: .init(mode: .walk)).first)
        #expect(await backend.calls == ["geocode Sample Cafe", "search Sample Cafe"])
        #expect(route.origin == backend.item.place.endpoint)
        #expect(route.destination.coordinate == .init(lat: 1, lon: 2))
        #expect(route.mode == .walk)
    }

    @Test("Route requests keep the resolved native place and use coordinates for a bare endpoint")
    @MainActor func preservesNativeMapItem() throws {
        let place = FakeMapKitBackend.target(id: "station", name: "Station").place
        let native = MKMapItem(location: CLLocation(latitude: 12, longitude: 34), address: nil)
        let source = MapResolvedTarget(place: place, nativeBox: NativeMapItemBox(native))
        let destination = MapResolvedTarget(place: place)
        for mode in [MapTransportMode.walk, .transit] {
            let request = LiveMapKitBackend().routeRequest(source, destination, mode, nil, nil)
            #expect(request.source === native)
            let coordinate = try #require(request.destination?.location.coordinate)
            #expect(coordinate.latitude == place.coordinate.lat && coordinate.longitude == place.coordinate.lon)
        }
    }

    @Test("Both forms of Place ID reload the same detail")
    func reloadPlace() async throws {
        let backend = FakeMapKitBackend()
        let service = MapsService(backend: backend)
        let bare = try await service.get("sample-id")
        #expect(try await service.get("place:sample-id") == bare)
        #expect(bare.fullAddress == backend.item.place.fullAddress)
        #expect(await backend.calls == Array(repeating: "place sample-id", count: 2))
    }

    @Test("MapKit errors retain stable retry and exit semantics")
    func translateErrors() {
        for (code, expected): (MKError.Code, String) in [
            (.loadingThrottled, "maps_throttled"), (.serverFailure, "maps_unavailable"),
            (.placemarkNotFound, "place_not_found"), (.directionsNotFound, "route_not_found")
        ] {
            let retry = code == .loadingThrottled || code == .serverFailure
            let error = MapKitErrorTranslator.translate(MKError(code), context: .place)
            #expect(error.code == expected && error.retrySafe == retry)
            #expect(error.exitCode == (retry ? .runtimeOrUncertainFailure : .notFound))
        }
    }

    @Test("Look Around writes an 800x600 JPEG and replaces it only with overwrite")
    func publishImages() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let backend = FakeMapKitBackend()
        let service = MapsService(backend: backend, homeDirectoryURL: folder)
        let url = folder.appendingPathComponent("image.jpg")
        let receipt = try await service.lookAround(at: "1,2", out: url.path)
        try verifyImage(url, receipt)
        let original = try Data(contentsOf: url)
        await #expect {
            try await service.lookAround(at: "1,2", out: url.path)
        } throws: { ($0 as? SmithError)?.code == "destination_exists" }
        #expect(try Data(contentsOf: url) == original)
        #expect(await backend.calls == ["look-around"])
        try verifyImage(url, try await service.lookAround(at: "1,2", out: url.path, overwrite: true))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["image.jpg"])
    }

    private func verifyImage(_ url: URL, _ receipt: MapImageReceipt) throws {
        let data = try Data(contentsOf: url)
        let reader = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(reader) as String? == UTType.jpeg.identifier)
        let raster = try #require(CGImageSourceCreateImageAtIndex(reader, 0, nil))
        #expect(raster.width == 800 && raster.height == 600)
        #expect(receipt.bytes == data.count && receipt.center == .init(lat: 1, lon: 2))
    }

    @Test("Path refusals precede rendering and missing scenes leave no file")
    func protectedImages() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let backend = FakeMapKitBackend(sceneAvailable: false)
        let service = MapsService(backend: backend, homeDirectoryURL: root)
        let link = root.appendingPathComponent("link")
        try files.createSymbolicLink(at: link, withDestinationURL: root)
        for path in ["Library/Messages/photo", "Library/Mail/photo", "link/photo", "link"] {
            let out = root.appendingPathComponent(path).path
            await #expect {
                try await service.lookAround(at: "a place", out: out)
            } throws: { ($0 as? SmithError)?.code == "protected_output_path" }
        }
        #expect(await backend.calls.isEmpty)
        let street = root.appendingPathComponent("street.jpg").path
        await #expect {
            try await service.lookAround(at: "1,2", out: street)
        } throws: { ($0 as? SmithError)?.code == "look_around_unavailable" }
        #expect(try files.contentsOfDirectory(atPath: root.path) == ["link"])
    }
}

extension MapsSlice1Tests {
    @Test("Bounds, invalid timestamps, and invalid locations use the CLI error envelope")
    func cliArgumentErrors() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let route = ["directions", "--origin", "1,2", "--destination", "3,4"]
        let cases: [([String], String)] = [
            (route + ["--depart-at", "2026-12-07T18:00:01Zbad"], "usage_error"),
            (route + ["--mode", "bus"], "usage_error"),
            (["search", "cafe", "--limit", "26"], "usage_error"),
            (["search", "cafe", "--near", "1,2", "--radius", "0.05"], "usage_error"),
            (["search", "cafe", "--near", "1,2", "--radius", "101"], "usage_error"),
            (["search", "cafe", "--radius", "1"], "usage_error"),
            (["get", "place:"], "invalid_location"),
            (["look-around", "--at", "91,0"], "invalid_location")
        ]
        for (arguments, expected) in cases {
            let output = try await TestCLI.runIsolated(binary, ["maps"] + arguments,
                                                       home: FileManager.default.temporaryDirectory.path)
            let envelope = try JSONDecoder().decode(SmithErrorEnvelope.self, from: Data(output.stdout.utf8))
            #expect(output.exitCode == 2 && output.stderr.isEmpty)
            #expect(envelope.error.code == expected)
        }
    }
}
