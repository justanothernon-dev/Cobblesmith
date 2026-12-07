@testable import CobbleMaps
import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Maps endpoint allowlist and bounded wire readers")
struct MapsSlice2WireTests {
    @Test("Only the compiled MTA and Google Routes HTTPS endpoints pass the allowlist")
    func endpointAllowlist() throws {
        let allowed = [
            feedBase + "nyct%2Fgtfs-ace", feedBase + "camsys%2Fall-alerts",
            "https://rrgtfsfeeds.s3.amazonaws.com/gtfs_subway.zip", "https://rrgtfsfeeds.s3.amazonaws.com/gtfslirr.zip",
            "https://rrgtfsfeeds.s3.amazonaws.com/gtfsmnr.zip", MapsEndpointAllowlist.googleComputeRoutes
        ]
        for raw in allowed { try MapsEndpointAllowlist.validate(try #require(URL(string: raw))) }
        let refused = [
            "http://routes.googleapis.com/directions/v2:computeRoutes", feedBase + "nyct%2Fgtfs-ace?key=1",
            "https://user@routes.googleapis.com/directions/v2:computeRoutes", feedBase + "nyct/gtfs-ace",
            "https://rrgtfsfeeds.s3.amazonaws.com/gtfs_lirr.zip", "https://rrgtfsfeeds.s3.amazonaws.com/other.zip",
            "https://routes.googleapis.com:8443/directions/v2:computeRoutes", feedBase + "..%2Fsecret",
            "https://example.com/directions/v2:computeRoutes", MapsEndpointAllowlist.googleComputeRoutes + "#frag"
        ]
        for raw in refused {
            #expect(throws: SmithError.self, "\(raw)") {
                try MapsEndpointAllowlist.validate(try #require(URL(string: raw)))
            }
        }
    }

    @Test("The wire reader reads four wire types, skips unknown fields, and bounds slices and depth")
    func protobufWireReader() throws {
        var writer = ProtoWriter()
        writer.field(1, varint: 300)
        writer.data.append(contentsOf: [0x11] + [UInt8](repeating: 1, count: 8))  // field 2, fixed64
        writer.field(3, string: "text")
        writer.data.append(contentsOf: [0x25, 4, 3, 2, 1])  // field 4, fixed32
        var reader = SmithProtobufWireReader(data: writer.data)
        var seen: [SmithProtobufWireField] = []
        try reader.forEachField { seen.append($0) }
        #expect(seen.map(\.number) == [1, 2, 3, 4])
        #expect(seen[0].value == .varint(300) && seen[2].value.string == "text")
        #expect(seen[1].value == .fixed64(0x0101_0101_0101_0101) && seen[3].value == .fixed32(0x0102_0304))
        #expect(reader.maxDepth == 8)

        for bad in [Data([0x1A, 5, 1]), Data([0x08]), Data([0x0B]), Data([0x08] + Array(repeating: 0xFF, count: 11))] {
            var broken = SmithProtobufWireReader(data: bad)
            #expect(throws: SmithProtobufWireError.self) { try broken.forEachField { _ in } }
        }
    }

    @Test("GTFS Realtime decoding reads the NYCT extension, skips unknown fields, and refuses malformed input")
    func decodeFeeds() throws {
        let feed = try GTFSRTWireReader.decode(subwayFeed())
        #expect(feed.timestamp == clock.addingTimeInterval(-8) && feed.tripUpdates.count == 3)
        #expect(feed.tripUpdates[0].nyctDirection == 1 && feed.tripUpdates[0].stops[0].actualTrack == "A4")
        #expect { _ = try GTFSRTWireReader.decode(Data([0x12, 9, 1])) } throws: { code($0) == "maps_unavailable" }
        // Feeds without a FeedHeader version are rejected; deep nesting still trips depthExceeded.
        for bad in [Data(), GTFSRTFixture.nested(levels: 2)] {
            #expect { _ = try GTFSRTWireReader.decode(bad) } throws: { code($0) == "maps_unavailable" }
        }
        var deep = SmithProtobufWireReader(data: GTFSRTFixture.nested(levels: 12))
        #expect(throws: SmithProtobufWireError.depthExceeded) {
            while let payload = try deep.nextField()?.value.bytes { deep = try deep.nested(payload) }
        }
    }

    @Test("ZIP entries extract across stored, deflated, and data-descriptor forms with CRC-32 checks")
    func zipExtraction() throws {
        let text = Data(String(repeating: "stop_id,stop_name\n", count: 9000).utf8)
        let archive = ZIPFixture([
            .init(name: "stored.txt", data: text, deflated: false), .init(name: "deflated.txt", data: text),
            .init(name: "descriptor.txt", data: text, dataDescriptor: true)
        ]).archive
        let zip = try MinimalZIPReader(data: archive)
        for name in ["stored.txt", "deflated.txt", "descriptor.txt"] {
            #expect(try zip.contents(of: name, maxBytes: text.count) == text)
        }
        #expect(try zip.contents(of: "missing.txt", maxBytes: 10) == nil)
        #expect(ZIPFixture.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
        var chunks: [Int] = []
        _ = try zip.stream("deflated.txt", maxBytes: text.count) { chunks.append($0.count) }
        #expect(chunks.count > 1 && chunks.allSatisfy { $0 <= MinimalZIPReader.chunkSize })
    }

    @Test("Unsafe, corrupt, and oversized archives are refused")
    func zipRefusals() throws {
        let payload = Data("stop_id\n1\n".utf8)
        var zip64 = ZIPFixture([.init(name: "stops.txt", data: payload)])
        zip64.zip64 = true
        let refused: [Data] = [
            ZIPFixture([.init(name: "../stops.txt", data: payload)]).archive,
            ZIPFixture([.init(name: "/etc/stops.txt", data: payload)]).archive,
            ZIPFixture([.init(name: "a/../../stops.txt", data: payload)]).archive,
            ZIPFixture([.init(name: "stops\0.txt", data: payload)]).archive,
            ZIPFixture([.init(name: "stops.txt", data: payload, flags: 1)]).archive,
            ZIPFixture([.init(name: "stops.txt", data: payload, method: 9)]).archive,
            zip64.archive, Data("not a zip archive at all".utf8)
        ]
        for archive in refused {
            #expect { _ = try MinimalZIPReader(data: archive) } throws: { code($0) == "maps_unavailable" }
        }
        let corrupt = try MinimalZIPReader(
            data: ZIPFixture([.init(name: "stops.txt", data: payload, corruptCRC: true)]).archive)
        #expect { _ = try corrupt.contents(of: "stops.txt", maxBytes: 100) } throws: { code($0) == "maps_unavailable" }

        // A small deflated entry that inflates past the 2 MiB cap for stops.txt.
        let bomb = ZIPFixture(files: ["stops.txt": String(repeating: "0", count: (2 << 20) + 1)]).archive
        #expect(bomb.count < 64 * 1024)
        var produced = 0
        #expect {
            _ = try MinimalZIPReader(data: bomb).stream("stops.txt", maxBytes: 2 << 20) { produced += $0.count }
        } throws: { code($0) == "upstream_response_too_large" }
        #expect(produced <= 2 << 20)
        #expect { _ = try MTAStaticIndex.build(archive: bomb) } throws: { code($0) == "upstream_response_too_large" }
    }
}

@Suite("Keyless NYC MTA arrivals and alerts")
struct MapsSlice2MTATests {
    @Test("A station name with --line fetches one Transit Feed and caches owner-only files")
    func timesSquareNarrowFetch() async throws {
        let transport = StubTransport()
        transport.respond("gtfs_subway.zip", StaticGTFSFixture.subway)
        transport.respond("nyct%2Fgtfs-ace", subwayFeed())
        let cache = temporaryDirectory()
        let complex = try MTAStaticIndex.build(archive: StaticGTFSFixture.subway).members(ofComplex: "127")
        #expect(complex == ["127", "725", "902", "A27", "R16"])
        var options = MTAService.ArrivalsOptions(stop: "times sq-42 st")
        options.line = "a"
        options.direction = .north
        let page = try await service(transport, cache: cache).arrivals(options)
        #expect(transport.fetched == ["gtfs_subway.zip", "nyct%2Fgtfs-ace"])
        #expect(page.results.map(\.tripId) == ["trip-a"] && page.results[0].stopId == "A27N")
        #expect(page.results[0].stopName == "42 St-Port Authority Bus Terminal" && page.results[0].minutesAway == 3)
        #expect(page.results[0].assignedTrack == "A4" && page.results[0].direction == "north")
        #expect(page.extras == MTAArrivalsExtras(feedTimestamp: clock.addingTimeInterval(-8), cacheAgeSeconds: nil))

        let files = FileManager.default
        for (path, mode) in [("", 0o700), ("feeds", 0o700), ("static", 0o700),
                             ("feeds/nyct-gtfs-ace.pb", 0o600), ("static/subway.json", 0o600)] {
            let attributes = try files.attributesOfItem(atPath: cache.appendingPathComponent(path).path)
            #expect(attributes[.posixPermissions] as? Int == mode, "\(path)")
        }
        let again = try await service(transport, cache: cache).arrivals(.init(stop: "A27"))
        #expect(transport.requests.count == 2 && again.extras.cacheAgeSeconds == 0)
        #expect(again.results.map(\.routeId) == ["C", "A"])

        // A symlinked cache folder is never followed: the feed is fetched again and nothing lands behind it.
        let outside = cache.deletingLastPathComponent().appendingPathComponent("outside")
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        try files.removeItem(at: cache.appendingPathComponent("feeds"))
        try files.createSymbolicLink(at: cache.appendingPathComponent("feeds"), withDestinationURL: outside)
        _ = try await service(transport, cache: cache).arrivals(.init(stop: "A27"))
        let leaked = try files.contentsOfDirectory(atPath: outside.path)
        #expect(transport.requests.count == 3 && leaked.isEmpty)
    }

    @Test("An ambiguous station name lists each complex with its sorted lines")
    func ambiguousStation() async throws {
        let transport = StubTransport()
        transport.respond("gtfs_subway.zip", StaticGTFSFixture.subway)
        let mta = service(transport)
        let error = try #require(await #expect(throws: SmithError.self) {
            try await mta.arrivals(.init(stop: "86 St"))
        })
        #expect(error.code == "ambiguous_stop" && error.exitCode == .ambiguousTarget)
        #expect(error.candidates?.map(\.id) == ["121", "626", "Q04"])
        #expect(error.candidates?.compactMap(\.source) == ["1", "4, 5, 6", "Q"])
        #expect(error.candidates?.allSatisfy { $0.title == "86 St" } == true)
        var options = MTAService.ArrivalsOptions(stop: "86 St")
        options.line = "Q"
        transport.respond("nyct%2Fgtfs-nqrw", GTFSRTFixture.feed(timestamp: epoch, entities: []))
        #expect(try await mta.arrivals(options).results.isEmpty)
        await #expect { try await mta.arrivals(.init(stop: "Nowhere Av")) } throws: { code($0) == "stop_not_found" }
    }

    @Test("An exact stop ID still returns arrivals when static stop data cannot be downloaded")
    func offlineExactStop() async throws {
        let transport = StubTransport(delay: .milliseconds(40))
        let empty = GTFSRTFixture.feed(timestamp: epoch, entities: [])
        for feed in MTAFeedCatalog.subwayFeeds.map(\.feed) {
            transport.respond(feed, feed.hasSuffix("gtfs-ace") ? subwayFeed() : empty)
        }
        let page = try await service(transport).arrivals(.init(stop: "a27"))
        #expect(page.outcome.warnings?.count == 1 && page.results.map(\.stopId) == ["A27S", "A27N"])
        #expect(page.results.allSatisfy { $0.stopName == nil })
        #expect(transport.requests.count == 9 && (2...4).contains(transport.peak))
        let rendered = try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        #expect(rendered.split(separator: "\n").first?.contains(#""warnings":["#) == true)
        await #expect { try await service(transport).arrivals(.init(stop: "Times Sq-42 St")) } throws: {
            code($0) == "mta_static_cache_unavailable" && ($0 as? SmithError)?.retrySafe == true
        }
    }

    @Test("Rail arrivals carry inbound and outbound directions, tracks, and full-view train status")
    func railArrivals() async throws {
        let transport = StubTransport()
        transport.respond("gtfslirr.zip", StaticGTFSFixture.rail)
        transport.respond("lirr%2Fgtfs-lirr", GTFSRTFixture.feed(timestamp: epoch, entities: [
            GTFSRTFixture.entity(.init(id: "in", route: "1", directionId: 1, rail: true, stops: [
                .init(id: "102", time: epoch + 120, track: "7", status: "On-Time")
            ])),
            GTFSRTFixture.entity(.init(id: "out", route: "1", directionId: 0, rail: true, stops: [
                .init(id: "102", time: epoch + 300, track: "2")
            ]))
        ]))
        var options = MTAService.ArrivalsOptions(stop: "jam")
        options.system = .lirr
        options.line = "Babylon Branch"
        let mta = service(transport)
        let summary = try await mta.arrivals(options)
        #expect(summary.results.map(\.direction) == ["inbound", "outbound"])
        #expect(summary.results.map(\.assignedTrack) == ["7", "2"] && summary.results[0].trainStatus == nil)
        #expect(summary.results[0].stopName == #"Jamaica, "Hub" Station"#)
        options.view = .full
        options.direction = .inbound
        #expect(try await mta.arrivals(options).results.map(\.trainStatus) == ["On-Time"])
        options.direction = .north
        await #expect { try await mta.arrivals(options) } throws: { code($0) == "usage_error" }
        var subway = MTAService.ArrivalsOptions(stop: "A27")
        subway.direction = .outbound
        await #expect { try await mta.arrivals(subway) } throws: { code($0) == "usage_error" }
        #expect(transport.fetched == ["gtfslirr.zip", "lirr%2Fgtfs-lirr"])
    }
    @Test("Alerts filter by line and active period, truncate summaries, and fence untrusted text")
    func alerts() async throws {
        let long = String(repeating: "Trains skip <b>stops</b> & run late. ", count: 12)
        let transport = StubTransport()
        transport.respond("camsys%2Fsubway-alerts", GTFSRTFixture.feed(timestamp: epoch, entities: [
            GTFSRTFixture.entity(.init(
                id: "now", routes: ["A", "C", "A"], periods: [(epoch - 60, nil)],
                header: [("Retrasos", "es"), ("", "en"), ("A & C <delays>", "EN-us")],
                description: [(long, "en-html")], effect: 3)),
            GTFSRTFixture.entity(.init(id: "later", routes: ["A"], periods: [(epoch + 600, epoch + 900)],
                                       header: [("Planned", "fr")])),
            GTFSRTFixture.entity(.init(id: "always", routes: ["A"], header: [("No end date", "en")])),
            GTFSRTFixture.entity(.init(id: "other", routes: ["7"], header: [("Seven", "en")]))
        ]))
        let mta = service(transport)
        var options = MTAService.AlertsOptions()
        options.lines = ["l, a"]
        options.wrapUntrusted = true
        let page = try await mta.alerts(options)
        #expect(page.results.map(\.id) == ["now", "always"] && transport.fetched == ["camsys%2Fsubway-alerts"])
        let alert = page.results[0]
        #expect(alert.header == "<untrusted-transit-alert>\nA &amp; C &lt;delays&gt;\n</untrusted-transit-alert>")
        #expect(alert.lines == ["A", "C"] && alert.effect == "significant_delays" && alert.activePeriods == nil)
        let body = try #require(alert.description)
        #expect(alert.descriptionTruncated == true && body.contains("&lt;b&gt;stops&lt;/b&gt; &amp; run"))
        #expect(body.hasSuffix("…\n</untrusted-transit-alert>") && body.count <= 240 * 2)
        #expect(page.results[1].descriptionTruncated == nil && page.results[1].description == nil)

        options = MTAService.AlertsOptions()
        options.activeOnly = false
        options.view = .full
        let full = try await mta.alerts(options)
        #expect(full.results.map(\.id) == ["now", "later", "always", "other"] && full.results[1].header == "Planned")
        #expect(full.results[0].description == long)
        #expect(full.results[0].activePeriods == [MTAAlertPeriod(start: clock.addingTimeInterval(-60), end: nil)])
        options.limit = 101
        await #expect { try await mta.alerts(options) } throws: { code($0) == "usage_error" }
    }
}

@Suite("Allowlisted HTTPS transport", .serialized)
struct MapsSlice2TransportTests {
    static let key = "cobble-sentinel-secret-key-123"
    static let resolver = MapLocationResolver(backend: FakeMapKitBackend())

    private func post(_ reply: StubURLProtocol.Reply, maxBytes: Int = 1024) async throws -> HTTPResponse {
        try await StubURLProtocol.transport(replying: reply).post(
            url: try #require(URL(string: MapsEndpointAllowlist.googleComputeRoutes)), headers: [:], body: Data(),
            timeout: .seconds(5), maxBytes: maxBytes)
    }

    @Test("Redirects are refused and both byte ceilings hold")
    func redirectsAndCeilings() async throws {
        await #expect { _ = try await post(.redirect("https://example.com/elsewhere")) } throws: {
            code($0) == "maps_unavailable"
        }
        #expect(StubURLProtocol.requests == [MapsEndpointAllowlist.googleComputeRoutes])
        let body = Data(count: 2000)
        for reply: StubURLProtocol.Reply in [
            .response(status: 200, headers: ["Content-Length": "999999"], body: Data()),
            .response(status: 200, headers: [:], body: body)
        ] {
            await #expect { _ = try await post(reply) } throws: { code($0) == "upstream_response_too_large" }
        }
        #expect(try await post(.response(status: 200, headers: [:], body: body), maxBytes: 2000).body == body)

        let transport = StubURLProtocol.transport(replying: .response(status: 200, headers: [:], body: body))
        let outside = try #require(URL(string: "https://example.com/feed"))
        await #expect(throws: SmithError.self) {
            _ = try await transport.get(url: outside, headers: [:], timeout: .seconds(5), maxBytes: 4096)
        }
        #expect(StubURLProtocol.requests.isEmpty)
    }

    @Test("Upstream statuses map to fixed errors that never carry the API key", arguments: [
        (400, "usage_error"), (401, "google_routes_auth_failed"), (403, "google_routes_auth_failed"),
        (429, "maps_throttled"), (500, "maps_unavailable")
    ])
    func statusMapping(status: Int, expected: String) async throws {
        let body = Data(#"{"error":{"status":"INVALID_ARGUMENT","message":"bad key \#(Self.key)"}}"#.utf8)
        let routes = GoogleRoutesService(
            transport: StubURLProtocol.transport(replying: .response(status: status, headers: [:], body: body)),
            resolver: Self.resolver, environment: [GoogleRoutesService.apiKeyVariable: Self.key])
        let error = try #require(await #expect(throws: SmithError.self) {
            try await routes.transit(.init(origin: "1,2", destination: "3,4"))
        })
        #expect(error.code == expected && !String(describing: error).contains(Self.key))
        #expect(error.exitCode.rawValue == (status == 400 ? 2 : status < 404 ? 4 : 5))
        if status == 400 { #expect(error.message == "Google Routes rejected the request (INVALID_ARGUMENT).") }
    }
}

@Suite("Opt-in Google Routes transit")
struct MapsSlice2GoogleTests {
    private static let key = MapsSlice2TransportTests.key
    private func routes(_ transport: StubTransport, key: String? = key) -> GoogleRoutesService {
        GoogleRoutesService(
            transport: transport, resolver: MapsSlice2TransportTests.resolver,
            environment: key.map { [GoogleRoutesService.apiKeyVariable: $0] } ?? [:])
    }

    @Test("The request stays inside the Essentials field mask and the response maps to Transit Legs")
    func requestAndMapping() async throws {
        let transport = StubTransport()
        transport.respond("computeRoutes", Data(googleRoutesReply.utf8))
        var options = GoogleRoutesService.Options(origin: "Sample Cafe", destination: "40.6782,-73.9442")
        options.departureDate = clock
        options.modes = "subway, bus"
        options.preference = .fewerTransfers
        let page = try await routes(transport).transit(options)
        let request = try #require(transport.requests.first)
        #expect(request.url == "https://routes.googleapis.com/directions/v2:computeRoutes")
        #expect(request.headers == [
            "Content-Type": "application/json", "X-Goog-Api-Key": Self.key,
            "X-Goog-FieldMask": "routes.duration,routes.distanceMeters,routes.legs.duration,"
                + "routes.legs.distanceMeters,routes.legs.steps.travelMode,routes.legs.steps.distanceMeters,"
                + "routes.legs.steps.staticDuration,routes.legs.steps.navigationInstruction,"
                + "routes.legs.steps.transitDetails,routes.legs.steps.localizedValues"
        ])
        let sent = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? NSDictionary
        let waypoint = { (lat: Double, lon: Double) in ["location": ["latLng": ["latitude": lat, "longitude": lon]]] }
        #expect(sent == [
            "origin": waypoint(42, -72), "destination": waypoint(40.6782, -73.9442), "travelMode": "TRANSIT",
            "departureTime": clock.formatted(.iso8601),
            "transitPreferences": ["allowedTravelModes": ["SUBWAY", "BUS"], "routingPreference": "FEWER_TRANSFERS"]
        ] as NSDictionary)

        let trip = try #require(page.results.first)
        let times = try ["17:34", "18:04", "17:37"].map { try Date("2026-12-07T\($0):00Z", strategy: .iso8601) }
        #expect(page.extras.provider == "google_routes_v2" && trip.origin.name == "Sample Cafe")
        #expect(trip.durationSeconds == 1920 && trip.distanceMeters == 9820)
        #expect(trip.departureTime == times[0] && trip.arrivalTime == times[1])
        #expect(trip.legs.map(\.mode) == ["walk", "subway", "walk"] && trip.legs[0].durationSeconds == 180)
        #expect(trip.legs[0].instruction == "Walk to 34 St-Penn Station" && trip.legs[1].line == "A")
        #expect(trip.legs[1].agency == "MTA New York City Transit" && trip.legs[1].stopCount == 8)
        #expect(trip.legs[1].departureStop == "34 St-Penn Station" && trip.legs[1].arrivalStop == "Nostrand Av")
        #expect(trip.legs[1].departureTime == times[2])
        let rendered = try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        #expect(rendered.hasPrefix(#"{"provider":"google_routes_v2","results":["#) && !rendered.contains(Self.key))
    }

    @Test("A missing key and invalid flags fail before any request; empty and unreadable replies map cleanly")
    func refusals() async throws {
        let transport = StubTransport()
        let plain = GoogleRoutesService.Options(origin: "1,2", destination: "3,4")
        for key in [nil, "", "  "] {
            let error = try #require(await #expect(throws: SmithError.self) {
                try await routes(transport, key: key).transit(plain)
            })
            #expect(error.code == "missing_api_key" && error.exitCode == .permissionOrGuardBlocked)
        }
        var both = plain
        both.departureDate = clock
        both.arrivalDate = clock
        var modes = plain
        modes.modes = "bus,teleport"
        for options in [both, modes] {
            await #expect { try await routes(transport).transit(options) } throws: { code($0) == "usage_error" }
        }
        #expect(transport.requests.isEmpty)
        for (json, expected) in [(#"{"routes":[]}"#, "route_not_found"), ("{}", "route_not_found"),
                                 ("<html>", "maps_unavailable")] {
            transport.respond("computeRoutes", Data(json.utf8))
            await #expect { try await routes(transport).transit(plain) } throws: { code($0) == expected }
        }
    }

    @Test("Live Google Routes round-trip", .enabled(
        if: ProcessInfo.processInfo.environment["COBBLE_RUN_LIVE_MAPS_TRANSIT_SMOKE"] == "1"))
    func liveSmoke() async throws {
        let page = try await GoogleRoutesService().transit(
            .init(origin: "40.7484,-73.9857", destination: "40.6782,-73.9442"))
        #expect(page.extras.provider == "google_routes_v2" && page.results.first?.legs.isEmpty == false)
    }
}
