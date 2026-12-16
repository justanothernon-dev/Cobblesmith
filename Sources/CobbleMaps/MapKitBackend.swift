import AppKit
import CGeoServices
import MapKit
import os
import SmithCore

public protocol MapKitBackend: Sendable {
    func search(query: String, near: MapCoordinate?, radiusMeters: Double, limit: Int, transitOnly: Bool)
        async throws -> [MapResolvedTarget]
    func place(identifier: String) async throws -> MapResolvedTarget
    func geocode(address: String, limit: Int) async throws -> [MapResolvedTarget]
    func directions(
        origin: MapResolvedTarget, destination: MapResolvedTarget, mode: MapTransportMode,
        departureDate: Date?, arrivalDate: Date?
    ) async throws -> [MapRoute]
    func stationBoard(target: MapResolvedTarget) async throws -> StationBoardSnapshot
    func transit(
        origin: MapResolvedTarget, destination: MapResolvedTarget, departureDate: Date?, arrivalDate: Date?,
        maximumRoutes: Int
    ) async throws -> [TransitItinerary]
    func renderLookAround(coordinate: MapCoordinate, width: Int, height: Int) async throws -> RenderedMapImage
}

@MainActor
public struct LiveMapKitBackend: MapKitBackend {
    public nonisolated init() {}

    private func bounded<Value: Sendable>(
        _ context: MapKitErrorTranslator.Context,
        cancel: @escaping @MainActor @Sendable () -> Void,
        operation: @escaping @MainActor @Sendable () async throws -> Value
    ) async throws -> Value {
        do {
            return try await AsyncTimeout.withTimeout(
                after: .seconds(15), timeoutError: MapKitErrorTranslator.timeout,
                onCancel: { Task { @MainActor in cancel() } }, operation: operation
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MapKitErrorTranslator.translate(error, context: context)
        }
    }

    public func search(
        query: String, near: MapCoordinate?, radiusMeters: Double, limit: Int, transitOnly: Bool
    ) async throws -> [MapResolvedTarget] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let near {
            request.regionPriority = .required
            request.region = MKCoordinateRegion(
                center: near.location.coordinate,
                latitudinalMeters: radiusMeters * 2,
                longitudinalMeters: radiusMeters * 2)
        }
        if transitOnly {
            request.resultTypes = .pointOfInterest
            request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.publicTransport])
        }
        let search = MKLocalSearch(request: request)
        return try await bounded(
            .place, cancel: { search.cancel() },
            operation: {
                let items = try await search.start().mapItems
                let center = near?.location
                return items
                    .filter { item in center.map { $0.distance(from: item.location) <= radiusMeters } ?? true }
                    .prefix(limit).map(Self.item)
            })
    }

    public func place(identifier: String) async throws -> MapResolvedTarget {
        guard let identifier = MKMapItem.Identifier(rawValue: identifier) else {
            throw MapKitErrorTranslator.placeMissing
        }
        let request = MKMapItemRequest(mapItemIdentifier: identifier)
        return try await bounded(
            .place, cancel: { request.cancel() },
            operation: {
                try await Self.item(request.mapItem)
            })
    }

    public func geocode(address: String, limit: Int) async throws -> [MapResolvedTarget] {
        guard let request = MKGeocodingRequest(addressString: address) else {
            throw MapKitErrorTranslator.placeMissing
        }
        return try await bounded(
            .place, cancel: { request.cancel() },
            operation: {
                try await request.mapItems.prefix(limit).map(Self.item)
            })
    }

    private static func item(_ item: MKMapItem) -> MapResolvedTarget {
        func text(_ raw: String?) -> String? {
            let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value == "" ? nil : value
        }
        let address = item.addressRepresentations
        let coordinate = item.location.coordinate
        let alternates = item.alternateIdentifiers.map(\.rawValue).sorted()
        let place = MapPlace(
            id: item.identifier?.rawValue, name: text(item.name),
            coordinate: .init(lat: coordinate.latitude, lon: coordinate.longitude),
            shortAddress: text(item.address?.shortAddress), cityWithContext: text(address?.cityWithContext),
            category: MapPlace.category(item.pointOfInterestCategory?.rawValue), distanceMeters: nil, mapsUrl: nil,
            fullAddress: text(item.address?.fullAddress), cityName: text(address?.cityName),
            regionName: text(address?.regionName), regionCode: address?.region?.identifier,
            phone: text(item.phoneNumber), url: item.url?.absoluteString, timeZone: item.timeZone?.identifier,
            alternateIds: alternates.isEmpty ? nil : alternates
        )
        return MapResolvedTarget(place: place, nativeBox: NativeMapItemBox(item))
    }
}

extension LiveMapKitBackend {
    func routeRequest(
        _ origin: MapResolvedTarget, _ destination: MapResolvedTarget, _ mode: MapTransportMode,
        _ departure: Date?, _ arrival: Date?
    ) -> MKDirections.Request {
        let request = MKDirections.Request()
        request.source = origin.nativeBox?.item ?? MKMapItem(location: origin.place.coordinate.location, address: nil)
        request.destination =
            destination.nativeBox?.item ?? MKMapItem(location: destination.place.coordinate.location, address: nil)
        request.transportType = mode.transport
        request.departureDate = departure
        request.arrivalDate = arrival
        return request
    }

    public func directions(
        origin: MapResolvedTarget, destination: MapResolvedTarget, mode: MapTransportMode,
        departureDate: Date?, arrivalDate: Date?
    ) async throws -> [MapRoute] {
        let request = routeRequest(origin, destination, mode, departureDate, arrivalDate)
        request.requestsAlternateRoutes = true
        let directions = MKDirections(request: request)
        return try await bounded(
            .route, cancel: { directions.cancel() },
            operation: {
                try await directions.calculate().routes.map { route in
                    MapRoute(
                        name: route.name,
                        distanceMeters: Int(route.distance.rounded()),
                        durationSeconds: Int(route.expectedTravelTime.rounded()),
                        advisoryNotices: route.advisoryNotices.isEmpty ? nil : route.advisoryNotices,
                        steps: route.steps.map { step in
                            MapRouteStep(
                                instruction: step.instructions, distanceMeters: Int(step.distance.rounded()),
                                notice: step.notice)
                        }
                    )
                }
            })
    }
}

extension LiveMapKitBackend {
    public func stationBoard(target: MapResolvedTarget) async throws -> StationBoardSnapshot {
        try Task.checkCancellation()
        guard let item = target.nativeBox?.item else {
            return .init(hasTransitInfo: false, lines: [], systems: [], departures: [], incidents: [])
        }
        do {
            return try StationBoardSnapshot(dto: CGSBridge.stationBoard(from: item))
        } catch {
            throw MapKitErrorTranslator.translateBridge(error)
        }
    }

    public func transit(
        origin: MapResolvedTarget, destination: MapResolvedTarget, departureDate: Date?, arrivalDate: Date?,
        maximumRoutes: Int
    ) async throws -> [TransitItinerary] {
        let timepointKind: CGSTimepointKind = switch (departureDate, arrivalDate) {
        case (.some, _): .departAt
        case (_, .some): .arriveBy
        default: .none
        }
        let routes: [CGSTransitRouteDTO] = try await CGeoServicesTransitAdapter.run { complete in
            let originItem = origin.nativeBox?.item
            let destinationItem = destination.nativeBox?.item
            return CGSBridge.requestTransit(
                from: originItem, originLocation: originItem == nil ? origin.place.coordinate.location : nil,
                to: destinationItem,
                destinationLocation: destinationItem == nil ? destination.place.coordinate.location : nil,
                timepointKind: timepointKind, timepointDate: departureDate ?? arrivalDate,
                prioritization: .default, avoidedModes: [],
                maxRouteCount: UInt(maximumRoutes)
            ) { routes, error in
                if let error {
                    complete(.failure(MapKitErrorTranslator.translateBridge(error)))
                } else if let routes, !routes.isEmpty {
                    complete(.success(routes))
                } else {
                    complete(.failure(MapKitErrorTranslator.routeMissing))
                }
            }
        }
        return routes.map {
            TransitItinerary(dto: $0, origin: origin.place.endpoint, destination: destination.place.endpoint)
        }
    }
}

enum CGeoServicesTransitAdapter {
    static func run<Value: Sendable>(
        timeout: Duration = .seconds(15),
        timeoutError: SmithError = MapKitErrorTranslator.timeout,
        submit: @escaping @MainActor @Sendable (
            @escaping @Sendable (Result<Value, any Error>) -> Void
        ) -> CGSCancelToken
    ) async throws -> Value {
        let cancelBox = LockedCancelBox()
        return try await AsyncTimeout.withTimeout(after: timeout, timeoutError: timeoutError) { completion in
            let task = Task { @MainActor in
                guard !Task.isCancelled else { return }
                cancelBox.install(submit { completion.resume(with: $0) })
            }
            return { cancelBox.cancel(task: task) }
        }
    }
}

private struct LockedCancelBox: Sendable {
    private struct State: Sendable {
        var token: CGSCancelToken?
        var cancelled = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func install(_ token: CGSCancelToken) {
        let shouldCancel = state.withLock { state in
            guard !state.cancelled else { return true }
            state.token = token
            return false
        }
        if shouldCancel { token.cancel() }
    }

    func cancel(task: Task<Void, Never>) {
        task.cancel()
        let token = state.withLock { state in
            state.cancelled = true
            let token = state.token
            state.token = nil
            return token
        }
        token?.cancel()
    }
}

extension LiveMapKitBackend {
    public func renderLookAround(coordinate: MapCoordinate, width: Int, height: Int) async throws
        -> RenderedMapImage {
        let request = MKLookAroundSceneRequest(coordinate: coordinate.location.coordinate)
        return try await bounded(
            .render, cancel: { request.cancel() },
            operation: {
                guard let scene = try await request.scene else { throw MapKitErrorTranslator.sceneMissing }
                let options = MKLookAroundSnapshotter.Options()
                let size = CGSize(width: width, height: height)
                options.size = size
                let snapshotter = MKLookAroundSnapshotter(scene: scene, options: options)
                return try await bounded(
                    .render, cancel: { snapshotter.cancel() },
                    operation: {
                        try await Self.image(snapshotter.snapshot.image, size: size, center: coordinate)
                    })
            })
    }

    private static func image(_ image: NSImage, size: CGSize, center: MapCoordinate) throws -> RenderedMapImage {
        guard let original = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw MapKitErrorTranslator.renderFailed
        }
        let width = Int(size.width)
        let height = Int(size.height)
        if original.width == width && original.height == height {
            return RenderedMapImage(cgImage: original, coordinate: center)
        }
        // AppKit can return a backing raster at the display scale. Export the requested pixel dimensions.
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw MapKitErrorTranslator.renderFailed }
        context.interpolationQuality = .high
        context.draw(original, in: CGRect(origin: .zero, size: size))
        guard let scaled = context.makeImage() else { throw MapKitErrorTranslator.renderFailed }
        return RenderedMapImage(cgImage: scaled, coordinate: center)
    }
}
