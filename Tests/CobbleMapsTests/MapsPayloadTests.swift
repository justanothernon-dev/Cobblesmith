@testable import CobbleMaps
import Foundation
import SmithCore
import Testing

@Suite("Maps locked payloads and defaults")
struct MapsPayloadTests {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000)

    private func keys(_ value: some Encodable) throws -> Set<String> {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any]
        return Set(try #require(object).keys)
    }

    // Proves --radius is read as miles, defaults to 3, and search results link to the place.
    @Test func searchRadiusInMilesAndPlaceLink() async throws {
        let backend = FakeMapKitBackend()
        let service = MapsService(backend: backend)
        var options = MapsService.SearchOptions()
        options.near = "1,2"
        let item = try #require(try await service.search("coffee", options: options).first)
        #expect(await backend.searchRadius == 3 * 1609.344)
        options.radiusMiles = 0.5
        _ = try await service.search("coffee", options: options)
        #expect(await backend.searchRadius == 0.5 * 1609.344)
        #expect(item.mapsUrl == "https://maps.apple.com/place?place-id=sample-id")
    }

    // Proves a temporary directory inside protected Apple data fails closed without creating anything.
    @Test func protectedTemporaryDirectoryStaysUntouched() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = root.appendingPathComponent("home")
        let protected = home.appendingPathComponent("Library/Messages")
        try files.createDirectory(at: protected, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let backend = FakeMapKitBackend()
        let service = MapsService(backend: backend, homeDirectoryURL: home, temporaryDirectory: protected)
        await #expect {
            try await service.lookAround(at: "1,2")
        } throws: { ($0 as? SmithError)?.exitCode == .permissionOrGuardBlocked }
        #expect(try files.contentsOfDirectory(atPath: protected.path).isEmpty)
        #expect(await backend.calls.isEmpty)
    }

    // Proves stray spaces after place: are ignored and an empty identifier never builds a place link.
    @Test func placeIdentifierEdges() throws {
        #expect(try MapLocationSpec.parse("place:  sample-id ", flagName: "at") == .placeID("sample-id"))
        let link = MapsURL.place(id: "", name: nil, coordinate: .init(lat: 1, lon: 2))
        #expect(link == "https://maps.apple.com/?ll=1.0,2.0")
    }

    // Proves a place without an identifier links by coordinate and URL-encoded name.
    @Test func placeLinkWithoutIdentifier() {
        let link = MapsURL.place(id: nil, name: "Sample & Co + Park", coordinate: .init(lat: 1.5, lon: -2))
        #expect(link == "https://maps.apple.com/?ll=1.5,-2.0&q=Sample%20%26%20Co%20%2B%20Park")
    }

    // Proves Apple's category prefix is stripped and the rest is lowercase kebab case.
    @Test func categoryNames() {
        let expected = [
            "MKPOICategoryLandmark": "landmark", "MKPOICategoryPublicTransport": "public-transport",
            "MKPOICategoryCafe": "cafe", "MKPOICategoryATM": "atm", "MKPOICategoryEVCharger": "ev-charger"
        ]
        for (raw, name) in expected { #expect(MapPlace.category(raw) == name) }
        #expect(MapPlace.category(nil) == nil)
    }

    // Proves get drops the address parts only when the full address and city line are both present.
    @Test func getTrimsRedundantAddressParts() throws {
        func place(cityWithContext: String?) -> MapPlace {
            MapPlace(
                id: "sample-id", name: "Sample", coordinate: .init(lat: 1, lon: 2), shortAddress: "12 Sample St",
                cityWithContext: cityWithContext, category: nil, distanceMeters: nil, mapsUrl: nil,
                fullAddress: "12 Sample St, Example City", cityName: "Example City", regionName: "Example Region",
                regionCode: "EX", phone: nil, url: nil, timeZone: nil, alternateIds: nil)
        }
        let parts: Set = ["shortAddress", "cityName", "regionName", "regionCode"]
        #expect(try keys(place(cityWithContext: "Example City, EX").detailItem).isDisjoint(with: parts))
        #expect(try keys(place(cityWithContext: nil).detailItem).isSuperset(of: parts))
    }

    // Proves every mode returns at most three routes with the same timing keys and a directions link.
    @Test func topThreeRoutesWithUnifiedTiming() async throws {
        let backend = FakeMapKitBackend(routeCount: 5)
        let service = MapsService(backend: backend, now: { now })
        let timing: Set = ["durationSeconds", "departureTime", "arrivalTime", "mapsUrl"]
        for (mode, flag): (MapTransportMode, String) in [(.walk, "w"), (.drive, "d"), (.cycle, "c")] {
            let routes = try await service.directions(origin: "1,2", destination: "3,4", options: .init(mode: mode))
            #expect(routes.count == 3)
            let route = try #require(routes.first)
            #expect(try keys(route).isSuperset(of: timing))
            #expect(route.departureTime == now && route.arrivalTime == now.addingTimeInterval(15))
            #expect(route.mapsUrl == "https://maps.apple.com/?saddr=1.0,2.0&daddr=3.0,4.0&dirflg=\(flag)")
        }
        var arriving = MapRouteOptions(mode: .walk)
        arriving.arrivalDate = now
        let timed = try await service.directions(origin: "1,2", destination: "3,4", options: arriving)
        #expect(timed.first?.departureTime == now.addingTimeInterval(-15) && timed.first?.arrivalTime == now)
        let transit = try await service.transit(origin: "1,2", destination: "3,4")
        #expect(transit.count == 3)
        #expect(await backend.transitCall?.maximumRoutes == 3)
    }

    // Proves look-around without --out writes into a private cobble-maps temporary directory.
    @Test func lookAroundDefaultDestination() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let service = MapsService(
            backend: FakeMapKitBackend(), homeDirectoryURL: root.appendingPathComponent("home"),
            temporaryDirectory: root, now: { now })
        let receipt = try await service.lookAround(at: "1,2")
        let file = URL(fileURLWithPath: receipt.path)
        #expect(file.deletingLastPathComponent().lastPathComponent == "cobble-maps")
        // The default name carries the full date and time, so files from different days never collide.
        #expect(file.lastPathComponent.wholeMatch(of: /look-around-\d{8}T\d{6}\.\d{3}Z\.jpg/) != nil)
        #expect(files.fileExists(atPath: receipt.path))
        let folder = try files.attributesOfItem(atPath: file.deletingLastPathComponent().path)
        #expect(folder[.posixPermissions] as? Int == 0o700)
        #expect(try keys(receipt) == ["path", "bytes", "center"])
    }
}
