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
        let route = try #require(try await service.directions(origin: "Sample Cafe", destination: "1,2").first)
        #expect(await backend.calls == ["geocode Sample Cafe", "search Sample Cafe"])
        #expect(route.origin == backend.item.place.endpoint)
        #expect(route.destination.coordinate == .init(lat: 1, lon: 2))
        #expect(route.mode == .walk)
        #expect(route.steps.first?.transportType == nil)
        let eta = try await service.eta(origin: "place:sample-id", destination: "1,2")
        #expect(eta.mode == .transit)
        #expect(eta.origin == route.origin && eta.destination == route.destination)
    }

    @Test("Directions and ETA requests keep the resolved native place and use coordinates for a bare endpoint")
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

    @Test("Both forms of Place ID reload full detail by default")
    func reloadPlace() async throws {
        let backend = FakeMapKitBackend()
        let service = MapsService(backend: backend)
        let bare = try await service.place("sample-id")
        #expect(try await service.place("place:sample-id") == bare)
        #expect(bare.fullAddress == backend.item.place.fullAddress)
        #expect(try await service.place("sample-id", view: .summary).fullAddress == nil)
        #expect(await backend.calls == Array(repeating: "place sample-id", count: 3))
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

    @Test("Image publication preserves formats, dimensions, and overwrite semantics")
    func publishImages() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let backend = FakeMapKitBackend()
        let service = MapsService(backend: backend, homeDirectoryURL: folder)
        let url = folder.appendingPathComponent("image")
        var options = MapImageOptions(out: url.path)
        options.width = 160
        options.height = 128
        let receipt = try await service.snapshot(center: "1,2", options: options)
        try verifyImage(url, receipt, type: .jpeg, width: 320, height: 256)
        let original = try Data(contentsOf: url)
        await #expect {
            try await service.lookAround(at: "1,2", options: options)
        } throws: { ($0 as? SmithError)?.code == "destination_exists" }
        #expect(try Data(contentsOf: url) == original)
        #expect(await backend.calls == ["snapshot"])
        options.format = .png
        options.overwrite = true
        let replacement = try await service.lookAround(at: "1,2", options: options)
        try verifyImage(url, replacement, type: .png, width: 160, height: 128)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["image"])
    }

    private func verifyImage(_ url: URL, _ receipt: MapImageReceipt, type: UTType, width: Int, height: Int) throws {
        let data = try Data(contentsOf: url)
        let reader = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(reader) as String? == type.identifier)
        let raster = try #require(CGImageSourceCreateImageAtIndex(reader, 0, nil))
        #expect(raster.width == width && raster.height == height)
        #expect(receipt.widthPx == width && receipt.heightPx == height && receipt.bytes == data.count)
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
            let options = MapImageOptions(out: root.appendingPathComponent(path).path)
            await #expect {
                try await service.snapshot(center: "a place", options: options)
            } throws: { ($0 as? SmithError)?.code == "protected_output_path" }
        }
        #expect(await backend.calls.isEmpty)
        let options = MapImageOptions(out: root.appendingPathComponent("street.png").path)
        await #expect {
            try await service.lookAround(at: "1,2", options: options)
        } throws: { ($0 as? SmithError)?.code == "look_around_unavailable" }
        #expect(try files.contentsOfDirectory(atPath: root.path) == ["link"])
    }
}

extension MapsSlice1Tests {
    @Test("Bounds, invalid timestamps, and negative latitudes use the CLI error envelope")
    func cliArgumentErrors() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let route = ["eta", "--origin", "1,2", "--destination", "3,4"]
        let noOutput = ["snapshot", "--center", "1,2", "--out", "/unused"]
        let cases: [([String], String)] = [
            (["reverse", "-91.2,0", "--limit", "1"], "invalid_location"),
            (["reverse", "--unknown"], "usage_error"),
            (route + ["--depart-at", "2026-12-07T18:00:01Zbad"], "usage_error"),
            (route + ["--mode", "bus"], "usage_error"),
            (["search", "cafe", "--limit", "26"], "usage_error"),
            (["search", "cafe", "--near", "1,2", "--radius", "99"], "usage_error"),
            (["search", "cafe", "--category", "unknown"], "usage_error"),
            (["geocode", "address", "--limit", "11"], "usage_error"),
            (["reverse", "1,2", "--limit", "0"], "usage_error"),
            (noOutput + ["--span-meters", "500001"], "usage_error"),
            (noOutput + ["--format", "gif"], "usage_error"),
            (noOutput + ["--style", "other"], "usage_error")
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
