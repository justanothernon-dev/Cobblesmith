import CGeoServices
@testable import CobbleMaps
import Foundation
import MapKit
import SmithCore
import Synchronization
import Testing

struct MapsSlice2TransitTests {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000)

    private func board(_ lines: [String], departures: [StationBoardSnapshot.RawDeparture] = [],
                       incidents: [StationBoardSnapshot.RawIncident] = []) -> StationBoardSnapshot {
        .init(hasTransitInfo: true, lines: lines, systems: ["Metro"], departures: departures, incidents: incidents)
    }

    @Test func stationRankingAndReload() async throws {
        let candidates = [
            FakeMapKitBackend.target(id: "rich", name: "Central East", lat: 1),
            FakeMapKitBackend.target(id: nil, name: "CENTRAL", lat: 2),
            FakeMapKitBackend.target(id: "", name: "Central Square", lat: 3),
            FakeMapKitBackend.target(id: "tie", name: "Central West", lat: 4),
            FakeMapKitBackend.target(id: "shop", name: "Central", lat: 5),
            FakeMapKitBackend.target(id: "other", name: "Central North", lat: 6)
        ]
        let backend = FakeMapKitBackend(candidates: candidates, boards: [
            1: board(["A", "B", "C"]), 2: board(["A"]), 3: board(["A"]), 4: board(["A", "B", "D"]), 6: board(["F"])
        ])
        let service = MapsService(backend: backend)
        var request = MapsService.DeparturesOptions(station: "Central")
        request.near = "12,34"
        request.line = "a"
        let page = try await service.departures(request)
        #expect(page.extras.station.name == "CENTRAL")
        #expect(page.extras.otherStations?.map(\.id) == ["rich", "tie"])
        #expect(await backend.searchNear == MapCoordinate(lat: 12, lon: 34))
        #expect(await backend.searchRadius == 5000)
        #expect(await backend.searchLimit == 8)
        for candidate in try #require(page.extras.otherStations) {
            let reloaded = try await service.departures(.init(station: "place:\(candidate.id)"))
            #expect(reloaded.extras.station.id == candidate.id && reloaded.extras.lines == candidate.lines)
            #expect(reloaded.extras.otherStations == nil && reloaded.results.isEmpty)
            #expect(reloaded.resolvedExitCode == .success)
        }
        request.station = "near Central"
        #expect(try await service.departures(request).extras.station.id == "rich")
    }

    // Proves a station name searches public transport first, then widens, and lists each Place ID once.
    @Test func stationSearchPrefersPublicTransport() async throws {
        let address = FakeMapKitBackend.target(id: "address", name: "42 Sample Ave", lat: 9)
        let hub = FakeMapKitBackend.target(id: "hub", name: "Hub-42 St", lat: 1)
        let side = FakeMapKitBackend.target(id: "side", name: "Side Entrance", lat: 2)
        let boards = [1.0: board(["A", "B"]), 2.0: board(["A"])]
        func search(_ scripted: [String: [MapResolvedTarget]]) async throws -> (ids: [String], searches: [String]) {
            let backend = FakeMapKitBackend(boards: boards, scripted: scripted)
            let page = try await MapsService(backend: backend).departures(.init(station: "Hub-42 St"))
            let ids = [page.extras.station.id].compactMap { $0 } + (page.extras.otherStations?.map(\.id) ?? [])
            return (ids, await backend.searches)
        }
        let direct = try await search(["transit:Hub-42 St": [side, hub, side, hub], "Hub-42 St": [address]])
        #expect(direct.ids == ["hub", "side"] && direct.searches == ["transit:Hub-42 St"])
        let suffixed = try await search(["transit:Hub-42 St": [address], "Hub-42 St station": [side]])
        #expect(suffixed.ids == ["side"])
        #expect(suffixed.searches == ["transit:Hub-42 St", "Hub-42 St station"])
        let unfiltered = try await search(["Hub-42 St": [address, hub]])
        #expect(unfiltered.ids == ["hub"])
        #expect(unfiltered.searches == ["transit:Hub-42 St", "Hub-42 St station", "Hub-42 St"])
    }

    // Proves bus or single-line matches widen to "<name> station" so the larger subway station wins.
    @Test func singleLineStopsWidenToStationSearch() async throws {
        let stop = FakeMapKitBackend.target(id: "stop", name: "Grand Stop", lat: 1)
        let subway = FakeMapKitBackend.target(id: "subway", name: "Grand Station", lat: 2)
        let backend = FakeMapKitBackend(
            boards: [1: board(["Express"]), 2: board(["4", "5", "6"])],
            scripted: ["transit:Grand": [stop], "Grand station": [stop, subway]])
        let page = try await MapsService(backend: backend).departures(.init(station: "Grand"))
        #expect(page.extras.station.id == "subway")
        #expect(page.extras.otherStations?.map(\.id) == ["stop"])
        #expect(await backend.searches == ["transit:Grand", "Grand station"])
    }

    @Test func rejectsInvalidStationAndLimits() async throws {
        let backend = FakeMapKitBackend()
        let service = MapsService(backend: backend)
        for text in ["1,2", "place:sample-id", "shopping center"] {
            let code = text == "1,2" ? "usage_error" : "stop_not_found"
            await #expect {
                try await service.departures(.init(station: text))
            } throws: {
                let error = $0 as? SmithError
                return error?.code == code && error?.exitCode == (text == "1,2" ? .usageError : .notFound)
            }
        }
        for limit in [0, 51] {
            var options = MapsService.DeparturesOptions(station: "station")
            options.limit = limit
            await #expect { try await service.departures(options) } throws: {
                ($0 as? SmithError)?.code == "usage_error"
            }
        }
    }

    @Test func filtersSortsAndCountsCancelledDepartures() async throws {
        func row(_ line: String, _ seconds: Double, _ direction: String?, _ headsign: String?, _ status: String)
            -> StationBoardSnapshot.RawDeparture {
            .init(line: line, system: "Metro", direction: direction, headsign: headsign,
                  departureDate: now.addingTimeInterval(seconds), scheduledDepartureDate: now, liveStatus: status)
        }
        let rows = [row("A", 90, nil, "North", "delayed"), row("A", 0, "Northbound", "Zoo", "scheduled"),
                    row("A", -1, "North", nil, "on_time"), row("A", 0, "North", "Abbey", "canceled"),
                    row("A", 1, "South", nil, "on_time"), row("AA", 1, "North", nil, "on_time")]
        let backend = FakeMapKitBackend(boards: [42: board(["A", "AA"], departures: rows)])
        let reads = Mutex(0)
        let service = MapsService(backend: backend, now: {
            reads.withLock { $0 += 1 }
            return now
        })
        var request = MapsService.DeparturesOptions(station: "place:sample-id")
        request.line = "a"
        request.direction = "NORT"
        let page = try await service.departures(request)
        #expect(reads.withLock { $0 } == 1)
        #expect(page.results.map(\.liveStatus) == ["canceled", "scheduled", "delayed"])
        #expect(page.results.map(\.minutesAway) == [0, 0, 2])
        request.limit = 1
        #expect(try await service.departures(request).results.map(\.liveStatus) == ["canceled"])
    }

    @Test func incidentBoundariesTruncationAndFencing() async throws {
        let exact = String(repeating: "a", count: 240)
        let long = String(repeating: "b", count: 241)
        func incident(_ title: String, _ description: String, _ start: Double?, _ end: Double?,
                      blocking: Bool = false, lines: [String] = []) -> StationBoardSnapshot.RawIncident {
            .init(title: title, summary: " <&> ", fullDescription: description,
                  startDate: start.map(now.addingTimeInterval), endDate: end.map(now.addingTimeInterval),
                  isBlocking: blocking, affectedLines: lines)
        }
        let alerts = [incident("Ended", "", -60, 0), incident("Future", "", 1, nil),
                      incident(" Starts now ", exact, 0, 60), incident("Blocking", long, -10, nil, blocking: true),
                      incident("Other line", "", nil, nil, lines: ["AA"]), incident("Ongoing", " ok ", nil, nil)]
        let service = MapsService(backend: FakeMapKitBackend(boards: [42: board(["A"], incidents: alerts)]),
                                  now: { now })
        var request = MapsService.DeparturesOptions(station: "place:sample-id")
        request.line = "a"
        request.wrapUntrusted = true
        let results = try #require(try await service.departures(request).extras.incidents)
        let wrap = { (text: String) in SmithContentFence.wrap(text, tag: "untrusted-transit-alert") }
        #expect(results.map(\.title) == ["Blocking", "Starts now", "Ongoing"].map(wrap))
        #expect(results.map(\.description) == [String(repeating: "b", count: 239) + "…", exact, "ok"].map(wrap))
        #expect(results.map(\.descriptionTruncated) == [true, nil, nil])
        #expect(results[0].summary == wrap("<&>"))
        #expect(results[0].isBlocking == true && results[1].isBlocking == nil)
        request.wrapUntrusted = false
        let plain = try #require(try await service.departures(request).extras.incidents?.first)
        #expect(plain.title == "Blocking" && plain.descriptionTruncated == true)
    }

    @Test func incidentCapAfterSorting() async throws {
        let alerts: [StationBoardSnapshot.RawIncident] = (1...30).map { index in
            .init(title: String(index), summary: nil, fullDescription: nil,
                  startDate: now.addingTimeInterval(-Double(index)), endDate: nil,
                  isBlocking: index == 30, affectedLines: ["B"])
        }
        let service = MapsService(backend: FakeMapKitBackend(boards: [42: board(["B"], incidents: alerts)]),
                                  now: { now })
        let options = MapsService.DeparturesOptions(station: "place:sample-id")
        let results = try #require(try await service.departures(options).extras.incidents)
        #expect(results.count == 25 && results.first?.title == "30" && results.last?.title == "24")
    }

    @Test func transitOptionsAndItinerary() async throws {
        let backend = FakeMapKitBackend()
        let service = MapsService(backend: backend)
        var options = MapRouteOptions(mode: .transit)
        options.arrivalDate = now
        let routes = try await service.transit(origin: "place:sample-id", destination: "3,4", options: options)
        let call = try #require(await backend.transitCall)
        #expect(call.origin.id == "sample-id" && call.destination.coordinate == .init(lat: 3, lon: 4))
        #expect(call.arrivalDate == now && call.departureDate == nil)
        #expect(routes.first?.fareText == "1.50")
        options.departureDate = now
        await #expect {
            try await service.transit(origin: "1,2", destination: "3,4", options: options)
        } throws: { ($0 as? SmithError)?.exitCode == .usageError }
    }
}

private typealias RouteReply = @convention(block) (NSArray?, NSError?) -> Void

@objc private protocol NativeTokenMethods: AnyObject {
    @objc(initWithCompletion:) init(completion: @escaping RouteReply)
    func claimCompletion() -> RouteReply?
    func installRequest(_ request: NSObject)
}

private final class NativeRequestFixture: NSObject {
    let began = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let ended = DispatchSemaphore(value: 0)
    let cancellationCount = Mutex(0)

    @objc func cancel() {
        cancellationCount.withLock { $0 += 1 }
        began.signal()
        #expect(release.wait(timeout: .now() + 10) == .success)
        ended.signal()
    }
}

private final class ObservedCancelToken: CGSCancelToken, @unchecked Sendable {
    let cancellations = Mutex(0)
    override func cancel() {
        cancellations.withLock { $0 += 1 }
        super.cancel()
    }
}

extension MapsSlice2TransitTests {
    private func makeToken(_ callback: @escaping RouteReply) throws -> (CGSCancelToken, NativeTokenMethods) {
        _ = class_addProtocol(CGSCancelToken.self, NativeTokenMethods.self)
        let factory = try #require(CGSCancelToken.self as? NativeTokenMethods.Type)
        let methods = factory.init(completion: callback)
        return (try #require(methods as? CGSCancelToken), methods)
    }

    @Test func claimingReleasesRequestAndDeliversOnceAfterCancel() throws {
        let calls = Mutex(0)
        let (token, methods) = try makeToken { _, _ in calls.withLock { $0 += 1 } }
        weak var retainedRequest: NSObject?
        autoreleasepool {
            let request = NSObject()
            retainedRequest = request
            methods.installRequest(request)
        }
        #expect(retainedRequest != nil)
        let deliver = try #require(methods.claimCompletion())
        #expect(retainedRequest == nil)
        token.cancel()
        #expect(methods.claimCompletion() == nil)
        deliver(nil, nil)
        #expect(calls.withLock { $0 } == 1)
    }

    private func waitAsync(
        _ semaphore: DispatchSemaphore, seconds: TimeInterval = 10
    ) async -> DispatchTimeoutResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: semaphore.wait(timeout: .now() + seconds))
            }
        }
    }

    @Test(arguments: [false, true])
    func nativeCancellationSuppressesReplyAndDispatchesOnce(cancelBeforeInstall: Bool) async throws {
        let request = NativeRequestFixture()
        let (token, methods) = try makeToken { _, _ in Issue.record("Delivered after cancellation") }
        if cancelBeforeInstall { token.cancel() }
        methods.installRequest(request)
        token.cancel()
        token.cancel()
        #expect(methods.claimCompletion() == nil)
        #expect(await waitAsync(request.began) == .success)
        request.release.signal()
        #expect(await waitAsync(request.ended) == .success)
        #expect(request.cancellationCount.withLock { $0 } == 1)
    }

    @Test func cancellationClearsCapturedCompletionWithoutBlocking() async throws {
        final class BlockingMarker: NSObject, @unchecked Sendable {
            let began: DispatchSemaphore
            let release: DispatchSemaphore
            let finished: DispatchSemaphore
            init(began: DispatchSemaphore, release: DispatchSemaphore, finished: DispatchSemaphore) {
                self.began = began
                self.release = release
                self.finished = finished
            }
            deinit {
                began.signal()
                _ = release.wait(timeout: .now() + 10)
                finished.signal()
            }
        }
        let began = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        weak var captured: BlockingMarker?
        let token: CGSCancelToken = try autoreleasepool {
            let marker = BlockingMarker(began: began, release: release, finished: finished)
            captured = marker
            return try makeToken { _, _ in withExtendedLifetime(marker) {} }.0
        }
        #expect(captured != nil)
        token.cancel()
        #expect(await waitAsync(began) == .success)
        release.signal()
        #expect(await waitAsync(finished) == .success)
        #expect(captured == nil)
    }

    @Test func invalidNativeRequestCompletesSynchronously() {
        let errors = Mutex<[Int]>([])
        let token = CGSBridge.requestTransit(
            from: nil, originLocation: nil, to: nil, destinationLocation: nil, timepointKind: .none,
            timepointDate: nil, maxRouteCount: 1
        ) { routes, error in
            #expect(routes == nil)
            errors.withLock { $0.append((error as NSError?)?.code ?? 0) }
        }
        token.cancel()
        #expect(errors.withLock { $0.count == 1 && $0.first != 0 })
    }

    @Test func adapterIgnoresSecondCompletionAndPropagatesImmediateFailure() async throws {
        let value: Int = try await CGeoServicesTransitAdapter.run { reply in
            reply(.success(42))
            reply(.failure(MapKitErrorTranslator.routeMissing))
            return CGSCancelToken()
        }
        #expect(value == 42)
        await #expect {
            let _: Int = try await CGeoServicesTransitAdapter.run { reply in
                reply(.failure(MapKitErrorTranslator.routeMissing))
                return CGSCancelToken()
            }
        } throws: { ($0 as? SmithError)?.code == "route_not_found" }
    }

    @Test func timeoutCancelsInstalledTokenAndDiscardsLateReply() async throws {
        typealias Reply = @Sendable (Result<Int, any Error>) -> Void
        let token = ObservedCancelToken()
        let callback = Mutex<Reply?>(nil)
        await #expect {
            let _: Int = try await CGeoServicesTransitAdapter.run(timeout: .milliseconds(300)) { reply in
                callback.withLock { $0 = reply }
                return token
            }
        } throws: { ($0 as? SmithError)?.code == "maps_timeout" && ($0 as? SmithError)?.retrySafe == true }
        #expect(token.cancellations.withLock { $0 } == 1)
        let late = try #require(callback.withLock { $0 })
        late(.success(1))
    }

    @Test(arguments: [false, true])
    func taskCancellationRacingTokenInstallation(cancelBeforeInstall: Bool) async {
        let token = ObservedCancelToken()
        let (ready, signal) = AsyncStream<Void>.makeStream()
        let releaseSubmission = DispatchSemaphore(value: 0)
        let task = Task<Int, any Error> {
            defer { signal.finish() }
            return try await CGeoServicesTransitAdapter.run { _ in
                if cancelBeforeInstall {
                    signal.finish()
                    #expect(releaseSubmission.wait(timeout: .now() + 10) == .success)
                } else {
                    // The next main-actor turn begins only after submit returned and installed the token.
                    Task { @MainActor in signal.finish() }
                }
                return token
            }
        }
        for await _ in ready {}
        task.cancel()
        releaseSubmission.signal()
        await #expect(throws: CancellationError.self) { try await task.value }
        // Installation runs synchronously in the submitting main-actor turn.
        await MainActor.run {}
        #expect(token.cancellations.withLock { $0 } == 1)
    }

    @Test func alreadyCancelledTaskSkipsSubmission() async {
        let task = Task<Int, any Error> {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await CGeoServicesTransitAdapter.run { _ in
                Issue.record("Submitted after cancellation")
                return CGSCancelToken()
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
