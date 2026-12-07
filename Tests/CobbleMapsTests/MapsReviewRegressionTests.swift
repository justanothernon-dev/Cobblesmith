@testable import CobbleMaps
import Foundation
import SmithCore
import Testing
import os

@Suite("CobbleMaps review regression tests")
struct MapsReviewRegressionTests {
    @Test("MTACacheStore refuses leaf symlinks, non-0600 files, and non-0700 directories on read")
    func cacheStoreHardening() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let store = MTACacheStore(directoryURL: root)
        let files = FileManager.default

        try store.write(Data("first".utf8), folder: "feeds", name: "sample.pb", now: clock)
        #expect(store.read("feeds", "sample.pb", now: clock)?.data == Data("first".utf8))

        // Replace leaf with a symlink to an outside file: both read and write must refuse it.
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside.txt")
        try Data("secret".utf8).write(to: outside)
        let leaf = root.appendingPathComponent("feeds/sample.pb")
        try files.removeItem(at: leaf)
        try files.createSymbolicLink(at: leaf, withDestinationURL: outside)
        #expect(store.read("feeds", "sample.pb", now: clock) == nil)
        #expect(throws: (any Error).self) {
            try store.write(Data("overwrite".utf8), folder: "feeds", name: "sample.pb", now: clock)
        }
        #expect(try Data(contentsOf: outside) == Data("secret".utf8))
        #expect((try files.attributesOfItem(atPath: leaf.path)[.type] as? FileAttributeType) == .typeSymbolicLink)

        // A regular file with 0644 permissions must be rejected on read.
        try store.write(Data("ok".utf8), folder: "feeds", name: "loose.pb", now: clock)
        let loose = root.appendingPathComponent("feeds/loose.pb")
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: loose.path)
        #expect(store.read("feeds", "loose.pb", now: clock) == nil)

        // A folder widened to 0755 must be rejected on read.
        try store.write(Data("ok".utf8), folder: "static", name: "subway.json", now: clock)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("static").path)
        #expect(store.read("static", "subway.json", now: clock) == nil)
    }

    @Test("MTAStaticIndex refuses archives missing required GTFS CSV header columns")
    func staticIndexRequiresColumns() throws {
        let missingStopName = ZIPFixture(files: [
            "stops.txt": "stop_id,wrong_header\nA27,Times Sq\n",
            "routes.txt": "route_id\nA\n",
            "trips.txt": "trip_id,route_id\nt1,A\n",
            "stop_times.txt": "trip_id,stop_id\nt1,A27\n"
        ]).archive
        #expect { _ = try MTAStaticIndex.build(archive: missingStopName) } throws: { code($0) == "maps_unavailable" }

        let missingRouteId = ZIPFixture(files: [
            "stops.txt": "stop_id,stop_name\nA27,Times Sq\n",
            "routes.txt": "route_short_name\nA\n",
            "trips.txt": "trip_id,route_id\nt1,A\n",
            "stop_times.txt": "trip_id,stop_id\nt1,A27\n"
        ]).archive
        #expect { _ = try MTAStaticIndex.build(archive: missingRouteId) } throws: { code($0) == "maps_unavailable" }

        let brokenTransfers = ZIPFixture(files: [
            "stops.txt": "stop_id,stop_name\nA27,Times Sq\n",
            "routes.txt": "route_id\nA\n",
            "trips.txt": "trip_id,route_id\nt1,A\n",
            "stop_times.txt": "trip_id,stop_id\nt1,A27\n",
            "transfers.txt": "from_stop_id,transfer_type\nA27,2\n"
        ]).archive
        #expect { _ = try MTAStaticIndex.build(archive: brokenTransfers) } throws: { code($0) == "maps_unavailable" }
    }

    @Test("AsyncTimeout does not start work when the calling task is already cancelled")
    func asyncTimeoutSkipsWorkWhenPreCancelled() async {
        let timeoutError = SmithError(code: "maps_timeout", message: "Timed out.", exitCode: .runtimeOrUncertainFailure)
        let started = OSAllocatedUnfairLock(initialState: 0)
        let task = Task<Void, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                let _: Int = try await AsyncTimeout.withTimeout(after: .seconds(5), timeoutError: timeoutError) { _ in
                    started.withLock { $0 += 1 }
                    return { started.withLock { $0 += 10 } }
                }
                Issue.record("Expected CancellationError from callback overload")
            } catch is CancellationError {
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
            do {
                let _: Int = try await AsyncTimeout.withTimeout(
                    after: .seconds(5), timeoutError: timeoutError,
                    onCancel: { started.withLock { $0 += 100 } },
                    operation: {
                        started.withLock { $0 += 1000 }
                        return 1
                    }
                )
                Issue.record("Expected CancellationError from async overload")
            } catch is CancellationError {
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
        await task.value
        #expect(started.withLock { $0 } == 0)
    }

    @Test("GoogleRoutesService maps unknown 400 status to a fixed message and rejects malformed durations")
    func googleRoutesHardening() async throws {
        let resolver = MapLocationResolver(backend: FakeMapKitBackend())
        let transport = StubTransport()
        let routes = GoogleRoutesService(
            transport: transport, resolver: resolver, environment: [GoogleRoutesService.apiKeyVariable: "test-key"])

        transport.respond("computeRoutes", Data(#"{"error":{"status":"CUSTOM_UPSTREAM_ENUM"}}"#.utf8), status: 400)
        let badRequest = try #require(await #expect(throws: SmithError.self) {
            try await routes.transit(.init(origin: "1,2", destination: "3,4"))
        })
        #expect(badRequest.code == "usage_error")
        #expect(badRequest.message == "Google Routes rejected the request.")
        #expect(!badRequest.message.contains("CUSTOM_UPSTREAM_ENUM"))

        for badDuration in ["1e99s", "1e2s", "NaNs", "Infinitys", "-10s", "999999999s", "120"] {
            let reply = #"{"routes":[{"duration":"\#(badDuration)","distanceMeters":100,"legs":[]}]}"#
            transport.respond("computeRoutes", Data(reply.utf8))
            await #expect {
                try await routes.transit(.init(origin: "1,2", destination: "3,4"))
            } throws: { code($0) == "maps_unavailable" }
        }

        let bigWalk = #"{"travelMode":"WALK","staticDuration":"25000000s"}"#
        let transitStep = #"{"travelMode":"TRANSIT","transitDetails":{"stopDetails":"#
            + #"{"departureTime":"2026-12-07T18:00:00Z","arrivalTime":"2026-12-07T18:10:00Z"}}}"#
        let overflowReply = #"{"routes":[{"duration":"100s","distanceMeters":100,"legs":[{"steps":["#
            + "\(bigWalk),\(bigWalk),\(transitStep)]}]}]}"
        transport.respond("computeRoutes", Data(overflowReply.utf8))
        await #expect {
            try await routes.transit(.init(origin: "1,2", destination: "3,4"))
        } throws: { code($0) == "maps_unavailable" }
    }

    @Test("Empty HTTP 200 feeds fail without caching; oversized static archives propagate; exact stop checks --line")
    func mtaEmptyFeedAndStaticErrors() async throws {
        let cache = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let transport = StubTransport()
        transport.respond("gtfs_subway.zip", StaticGTFSFixture.subway)
        transport.respond("nyct%2Fgtfs-ace", Data())

        var options = MTAService.ArrivalsOptions(stop: "A27")
        options.line = "A"
        await #expect {
            try await service(transport, cache: cache).arrivals(options)
        } throws: { code($0) == "maps_unavailable" }
        #expect(MTACacheStore(directoryURL: cache).read("feeds", "nyct-gtfs-ace.pb", now: clock) == nil)

        // Exact stop ID with a line that does not serve that station returns stop_not_found.
        options.line = "7"
        await #expect {
            try await service(transport, cache: cache).arrivals(options)
        } throws: { code($0) == "stop_not_found" && ($0 as? SmithError)?.exitCode == .notFound }

        // Oversized static ZIP propagates upstream_response_too_large instead of mta_static_cache_unavailable.
        let bombTransport = StubTransport()
        let bomb = ZIPFixture(files: ["stops.txt": String(repeating: "0", count: (2 << 20) + 1)]).archive
        bombTransport.respond("gtfs_subway.zip", bomb)
        await #expect {
            try await service(bombTransport).arrivals(.init(stop: "Times Sq-42 St"))
        } throws: { code($0) == "upstream_response_too_large" && ($0 as? SmithError)?.retrySafe == false }
    }

    @Test("Alert active periods use half-open [start, end) with epoch-0 end and 240-char total summary cap")
    func alertBoundariesAndTruncation() async throws {
        let exact240 = String(repeating: "a", count: 240)
        let continuous241 = String(repeating: "b", count: 241)
        let transport = StubTransport()
        transport.respond("camsys%2Fsubway-alerts", GTFSRTFixture.feed(timestamp: epoch, entities: [
            GTFSRTFixture.entity(.init(
                id: "at-start", routes: ["A"], periods: [(epoch, epoch + 60)],
                header: [("Starts now", "en")], description: [(exact240, "en")])),
            GTFSRTFixture.entity(.init(
                id: "at-end", routes: ["A"], periods: [(epoch - 60, epoch)],
                header: [("Ended at exact boundary", "en")])),
            GTFSRTFixture.entity(.init(
                id: "epoch-zero-end", routes: ["A"], periods: [(nil, 0)],
                header: [("Expired at epoch 0", "en")])),
            GTFSRTFixture.entity(.init(
                id: "long-continuous", routes: ["A"], periods: [(epoch - 10, epoch + 10)],
                header: [("Long continuous", "en")], description: [(continuous241, "en")]))
        ]))

        let page = try await service(transport).alerts(.init())
        #expect(page.results.map(\.id) == ["at-start", "long-continuous"])
        #expect(page.results[0].description == exact240 && page.results[0].descriptionTruncated == nil)
        let clipped = try #require(page.results[1].description)
        #expect(clipped.count == 240 && clipped.hasSuffix("…") && page.results[1].descriptionTruncated == true)
    }
}
