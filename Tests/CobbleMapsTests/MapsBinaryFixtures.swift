@testable import CobbleMaps
import Compression
import Foundation
import SmithCore
import os

let clock = Date(timeIntervalSince1970: 1_796_664_600)
let epoch = Int(clock.timeIntervalSince1970)
let feedBase = "https://api-endpoint.mta.info/Dataservice/mtagtfsfeeds/"

func code(_ error: any Error) -> String? { (error as? SmithError)?.code }
func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("cbl-maps-\(UUID().uuidString)/cache")
}

func service(_ transport: StubTransport, cache: URL = temporaryDirectory()) -> MTAService {
    MTAService(transport: transport, cacheDirectoryURL: cache, now: { clock })
}

func subwayFeed() -> Data {
    GTFSRTFixture.feed(timestamp: epoch - 8, entities: [
        GTFSRTFixture.entity(.init(id: "trip-a", route: "A", nyctDirection: 1, stops: [
            .init(id: "A27N", time: epoch + 170, track: "A4"), .init(id: "A28N", time: epoch + 400)
        ])),
        GTFSRTFixture.entity(.init(id: "trip-c", route: "C", stops: [.init(id: "A27S", time: epoch + 60)])),
        GTFSRTFixture.entity(.init(id: "trip-gone", route: "A", stops: [.init(id: "A27N", time: epoch - 30)]))
    ])
}

let googleRoutesReply = #"""
        {"routes":[{"duration":"1920s","distanceMeters":9820,"legs":[{"steps":[
        {"travelMode":"WALK","distanceMeters":240,"staticDuration":"180s",
         "navigationInstruction":{"instructions":"Walk to 34 St-Penn Station"}},
        {"travelMode":"TRANSIT","transitDetails":{"headsign":"Far Rockaway-Mott Av","stopCount":8,
         "stopDetails":{"departureStop":{"name":"34 St-Penn Station"},"arrivalStop":{"name":"Nostrand Av"},
          "departureTime":"2026-12-07T17:37:00Z","arrivalTime":"2026-12-07T18:00:00Z"},
         "transitLine":{"name":"8 Avenue Express","nameShort":"A","vehicle":{"type":"SUBWAY"},
          "agencies":[{"name":"MTA New York City Transit"}]}}},
        {"travelMode":"WALK","distanceMeters":300,"staticDuration":"240s"}]}]}]}
        """#

struct ProtoWriter {
    var data = Data()

    static func message(_ build: (inout ProtoWriter) -> Void) -> Data {
        var writer = ProtoWriter()
        build(&writer)
        return writer.data
    }

    mutating func varint(_ value: UInt64) {
        var rest = value
        while rest >= 0x80 {
            data.append(UInt8(rest & 0x7F) | 0x80)
            rest >>= 7
        }
        data.append(UInt8(rest))
    }

    mutating func field(_ number: Int, varint value: UInt64) {
        varint(UInt64(number) << 3)
        varint(value)
    }

    mutating func field(_ number: Int, bytes: Data) {
        varint(UInt64(number) << 3 | 2)
        varint(UInt64(bytes.count))
        data.append(bytes)
    }

    mutating func field(_ number: Int, string: String?) {
        if let string { field(number, bytes: Data(string.utf8)) }
    }
}

enum GTFSRTFixture {
    struct Stop {
        var id: String
        var time: Int
        var track: String?
        var status: String?
    }

    struct Trip {
        var id: String
        var route: String
        var directionId: UInt64?
        var nyctDirection: UInt64?
        var rail = false
        var stops: [Stop]
    }

    struct Alert {
        var id: String
        var routes: [String]
        var periods: [(start: Int?, end: Int?)] = []
        var header: [(text: String, language: String)]
        var description: [(text: String, language: String)] = []
        var effect: UInt64?
    }

    static func feed(timestamp: Int, entities: [Data]) -> Data {
        ProtoWriter.message { feed in
            feed.field(1, bytes: ProtoWriter.message { header in
                header.field(1, string: "2.0")
                header.field(3, varint: UInt64(timestamp))
            })
            for entity in entities { feed.field(2, bytes: entity) }
            // An unknown trailing field must be skipped.
            feed.field(99, string: "ignored")
        }
    }

    static func entity(_ trip: Trip) -> Data {
        let descriptor = ProtoWriter.message { message in
            message.field(1, string: trip.id)
            message.field(5, string: trip.route)
            if let direction = trip.directionId { message.field(6, varint: direction) }
            if let direction = trip.nyctDirection {
                message.field(1001, bytes: ProtoWriter.message { nyct in
                    nyct.field(1, string: "train")
                    nyct.field(3, varint: direction)
                })
            }
        }
        return ProtoWriter.message { entity in
            entity.field(1, string: trip.id)
            entity.field(3, bytes: ProtoWriter.message { update in
                update.field(1, bytes: descriptor)
                for stop in trip.stops { update.field(2, bytes: stopTime(stop, rail: trip.rail)) }
            })
        }
    }

    private static func stopTime(_ stop: Stop, rail: Bool) -> Data {
        ProtoWriter.message { message in
            message.field(2, bytes: ProtoWriter.message { $0.field(2, varint: UInt64(stop.time)) })
            message.field(4, string: stop.id)
            guard stop.track != nil || stop.status != nil else { return }
            message.field(rail ? 1005 : 1001, bytes: ProtoWriter.message { ext in
                // NYCT carries the scheduled track in field 1 and the actual track in field 2.
                ext.field(rail ? 1 : 2, string: stop.track)
                if rail { ext.field(2, string: stop.status) }
            })
        }
    }

    static func entity(_ alert: Alert) -> Data {
        func translated(_ values: [(text: String, language: String)]) -> Data {
            ProtoWriter.message { message in
                for value in values {
                    message.field(1, bytes: ProtoWriter.message { translation in
                        translation.field(1, string: value.text)
                        translation.field(2, string: value.language)
                    })
                }
            }
        }
        return ProtoWriter.message { entity in
            entity.field(1, string: alert.id)
            entity.field(5, bytes: ProtoWriter.message { message in
                for period in alert.periods {
                    message.field(1, bytes: ProtoWriter.message { range in
                        if let start = period.start { range.field(1, varint: UInt64(start)) }
                        if let end = period.end { range.field(2, varint: UInt64(end)) }
                    })
                }
                for route in alert.routes {
                    message.field(5, bytes: ProtoWriter.message { $0.field(2, string: route) })
                }
                if let effect = alert.effect { message.field(7, varint: effect) }
                message.field(10, bytes: translated(alert.header))
                if !alert.description.isEmpty { message.field(11, bytes: translated(alert.description)) }
            })
        }
    }

    static func nested(levels: Int) -> Data {
        (0..<levels).reduce(Data()) { inner, _ in ProtoWriter.message { $0.field(2, bytes: inner) } }
    }
}

struct ZIPFixture {
    struct Entry {
        var name: String
        var data: Data
        var deflated = true
        var dataDescriptor = false
        var corruptCRC = false
        var flags: UInt16 = 0
        var method: UInt16?
    }

    var entries: [Entry]
    var zip64 = false
    init(_ entries: [Entry]) { self.entries = entries }

    init(files: [String: String], lineEnding: String = "\n") {
        entries = files.sorted { $0.key < $1.key }.map {
            Entry(name: $0.key, data: Data($0.value.replacingOccurrences(of: "\n", with: lineEnding).utf8))
        }
    }

    static func deflate(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        let capacity = data.count * 2 + 64
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                compression_encode_buffer(
                    target.bindMemory(to: UInt8.self).baseAddress.unsafelyUnwrapped, capacity,
                    source.bindMemory(to: UInt8.self).baseAddress.unsafelyUnwrapped, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return output.prefix(written)
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc = CRC32()
        [UInt8](data).withUnsafeBufferPointer { crc.update($0) }
        return crc.value
    }

    private static func little(_ value: some FixedWidthInteger) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    var archive: Data {
        var body = Data()
        var directory = Data()
        for entry in entries {
            let payload = entry.deflated ? Self.deflate(entry.data) : entry.data
            let method = entry.method ?? (entry.deflated ? 8 : 0)
            let flags = entry.flags | (entry.dataDescriptor ? 8 : 0)
            let crc = Self.checksum(entry.data) ^ (entry.corruptCRC ? 1 : 0)
            let sizes = Self.little(crc) + Self.little(UInt32(payload.count)) + Self.little(UInt32(entry.data.count))
            let name = Data(entry.name.utf8)
            let common = Self.little(UInt16(20)) + Self.little(flags) + Self.little(method) + Self.little(UInt32(0))
            let offset = UInt32(body.count)
            // With bit 3 set, the local header's CRC and sizes are zero and follow the data instead.
            body += Self.little(UInt32(0x0403_4B50)) + common
            body += entry.dataDescriptor ? Data(count: 12) : sizes
            body += Self.little(UInt16(name.count)) + Self.little(UInt16(0)) + name + payload
            if entry.dataDescriptor { body += Self.little(UInt32(0x0807_4B50)) + sizes }
            directory += Self.little(UInt32(0x0201_4B50)) + Self.little(UInt16(20)) + common + sizes
            directory += Self.little(UInt16(name.count)) + Data(count: 12) + Self.little(offset) + name
        }
        let count = zip64 ? UInt16.max : UInt16(entries.count)
        let end = Self.little(UInt32(0x0605_4B50)) + Data(count: 4) + Self.little(count) + Self.little(count)
            + Self.little(UInt32(directory.count)) + Self.little(UInt32(body.count)) + Self.little(UInt16(0))
        return body + directory + end
    }
}

enum StaticGTFSFixture {
    /// Subway stations and the lines that stop there. The first five form the Times Sq complex.
    static let stations: [(id: String, lines: [String])] = [
        ("127", ["1", "2", "3"]), ("725", ["7"]), ("902", ["GS"]), ("A27", ["E", "C", "A"]),
        ("R16", ["N", "Q", "R", "W"]), ("121", ["1"]), ("626", ["6", "5", "4"]), ("Q04", ["Q"])
    ]

    static func name(of station: String) -> String {
        if station == "A27" { return "42 St-Port Authority Bus Terminal" }
        return ["121", "626", "Q04"].contains(station) ? "86 St" : "Times Sq-42 St"
    }

    static var subway: Data {
        var stops = "stop_id,stop_name,location_type,parent_station\n"
        var stopTimes = "trip_id,arrival_time,stop_id\n"
        for station in stations {
            let name = name(of: station.id)
            stops += "\(station.id),\(name),1,\n"
            for suffix in ["N", "S"] { stops += "\(station.id)\(suffix),\(name),,\(station.id)\n" }
            for line in station.lines { stopTimes += "trip-\(line),08:00:00,\(station.id)N\n" }
        }
        let lines = Set(stations.flatMap(\.lines)).sorted()
        // The type 0 row between two 86 St stations must not join them into one complex.
        let transfers = "from_stop_id,to_stop_id,transfer_type\n127,725,2\n725,902,2\n902,A27,2\n"
            + "A27,R16,2\n127,127,2\n121,626,0\n"
        return ZIPFixture(files: [
            "stops.txt": stops, "stop_times.txt": stopTimes, "transfers.txt": transfers,
            "routes.txt": "route_id,route_short_name\n" + lines.map { "\($0),\($0)\n" }.joined(),
            "trips.txt": "route_id,service_id,trip_id\n" + lines.map { "\($0),weekday,trip-\($0)\n" }.joined()
        ]).archive
    }

    /// Rail archive with RFC 4180 quoting, CRLF line endings, a byte order mark, and no `transfers.txt`.
    static var rail: Data {
        ZIPFixture(
            files: [
                "stops.txt": "\u{FEFF}stop_id,stop_code,stop_name\n102,JAM,\"Jamaica, \"\"Hub\"\" Station\"\n"
                    + "237,NYK,Penn Station\n",
                "routes.txt": "route_id,route_short_name,route_long_name\n1,,\"Babylon Branch\"\n",
                "trips.txt": "route_id,service_id,trip_id\n1,weekday,rail-trip\n",
                "stop_times.txt": "trip_id,arrival_time,stop_id\nrail-trip,08:00:00,102\nrail-trip,08:20:00,237"
            ], lineEnding: "\r\n"
        ).archive
    }
}

final class StubTransport: MapsHTTPTransport, Sendable {
    struct Request: Sendable {
        let url: String
        let headers: [String: String]
        let body: Data?
    }

    private struct State {
        var responses: [String: HTTPResponse] = [:]
        var requests: [Request] = []
        var active = 0
        var peak = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    let delay: Duration
    init(delay: Duration = .zero) { self.delay = delay }
    var requests: [Request] { state.withLock(\.requests) }
    var peak: Int { state.withLock(\.peak) }
    var fetched: [String] { requests.compactMap { $0.url.split(separator: "/").last.map(String.init) }.sorted() }

    func respond(_ suffix: String, _ body: Data, status: Int = 200) {
        state.withLock { $0.responses[suffix] = HTTPResponse(statusCode: status, body: body) }
    }

    func get(url: URL, headers: [String: String], timeout: Duration, maxBytes: Int) async throws -> HTTPResponse {
        try await send(Request(url: url.absoluteString, headers: headers, body: nil))
    }

    func post(url: URL, headers: [String: String], body: Data, timeout: Duration, maxBytes: Int) async throws
        -> HTTPResponse {
        try await send(Request(url: url.absoluteString, headers: headers, body: body))
    }

    private func send(_ request: Request) async throws -> HTTPResponse {
        let response = state.withLock { state in
            state.requests.append(request)
            state.active += 1
            state.peak = max(state.peak, state.active)
            return state.responses.first { request.url.hasSuffix($0.key) }?.value
        }
        defer { state.withLock { $0.active -= 1 } }
        try await Task.sleep(for: delay)
        guard let response else { throw MapsTransitError.unavailable }
        return response
    }
}

final class StubURLProtocol: URLProtocol {
    enum Reply: Sendable {
        case response(status: Int, headers: [String: String], body: Data)
        case redirect(String)
    }

    private static let state = OSAllocatedUnfairLock<(reply: Reply?, requests: [String])>(
        initialState: (nil, []))

    static var requests: [String] { state.withLock(\.requests) }
    static func transport(replying reply: Reply) -> LiveMapsHTTPTransport {
        state.withLock { $0 = (reply, []) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return LiveMapsHTTPTransport(configuration: configuration)
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let reply = Self.state.withLock { state in
            state.requests.append(url.absoluteString)
            return state.reply
        }
        switch reply {
        case .response(let status, let headers, let body):
            respond(url, status: status, headers: headers, body: body)
        case .redirect(let location):
            guard let target = URL(string: location),
                let response = HTTPURLResponse(
                    url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": location])
            else { return }
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            // A refused redirect hands the 302 itself back to the task, so the stub finishes that response.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case nil: client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        }
    }

    private func respond(_ url: URL, status: Int, headers: [String: String], body: Data) {
        guard let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
