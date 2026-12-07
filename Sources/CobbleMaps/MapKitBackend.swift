import AppKit
import MapKit
import SmithCore

public protocol MapKitBackend: Sendable {
    func search(
        query: String, near: MapCoordinate?, radiusMeters: Double,
        category: String?, limit: Int
    ) async throws -> [ResolvedMapItem]
    func place(identifier: String) async throws -> ResolvedMapItem
    func geocode(address: String, limit: Int) async throws -> [ResolvedMapItem]
    func reverseGeocode(coordinate: MapCoordinate, limit: Int) async throws -> [ResolvedMapItem]
    // swiftlint:disable:next function_parameter_count
    func directions(
        origin: ResolvedMapItem, destination: ResolvedMapItem,
        mode: MapTransportMode, alternatives: Bool,
        departureDate: Date?, arrivalDate: Date?
    ) async throws -> [MapDirectionsResult]
    func eta(
        origin: ResolvedMapItem, destination: ResolvedMapItem,
        mode: MapTransportMode, departureDate: Date?, arrivalDate: Date?
    ) async throws -> MapETA
    // swiftlint:disable:next function_parameter_count
    func renderSnapshot(
        center: MapCoordinate, spanMeters: Double, width: Int, height: Int,
        scale: Int, style: MapSnapshotStyle
    ) async throws -> RenderedMapImage
    func renderLookAround(coordinate: MapCoordinate, width: Int, height: Int) async throws -> RenderedMapImage
}

extension MapCoordinate {
    var location: CLLocation { CLLocation(latitude: lat, longitude: lon) }
}

extension MapTransportMode {
    var transport: MKDirectionsTransportType {
        switch self {
        case .walk: .walking
        case .drive: .automobile
        case .cycle: .cycling
        case .transit: .transit
        }
    }
}

@MainActor
public struct LiveMapKitBackend: MapKitBackend {
    public nonisolated init() {}

    nonisolated static let categories: [String: MKPointOfInterestCategory] = [
        "cafe": .cafe, "restaurant": .restaurant, "pharmacy": .pharmacy, "hospital": .hospital,
        "transit": .publicTransport, "parking": .parking, "hotel": .hotel, "park": .park
    ]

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
        query: String, near: MapCoordinate?, radiusMeters: Double,
        category: String?, limit: Int
    ) async throws -> [ResolvedMapItem] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let near {
            request.regionPriority = .required
            request.region = MKCoordinateRegion(
                center: near.location.coordinate,
                latitudinalMeters: radiusMeters * 2,
                longitudinalMeters: radiusMeters * 2)
        }
        if let category, let poi = Self.categories[category] {
            request.resultTypes = .pointOfInterest
            request.pointOfInterestFilter = MKPointOfInterestFilter(including: [poi])
        }
        let search = MKLocalSearch(request: request)
        return try await bounded(
            .place, cancel: { search.cancel() },
            operation: {
                let items = try await search.start().mapItems
                guard let center = near?.location else { return items.prefix(limit).map(Self.item) }
                return items.filter { center.distance(from: $0.location) <= radiusMeters }
                    .prefix(limit).map(Self.item)
            })
    }

    public func place(identifier: String) async throws -> ResolvedMapItem {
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

    public func geocode(address: String, limit: Int) async throws -> [ResolvedMapItem] {
        guard let request = MKGeocodingRequest(addressString: address) else {
            throw MapKitErrorTranslator.placeMissing
        }
        return try await bounded(
            .place, cancel: { request.cancel() },
            operation: {
                try await request.mapItems.prefix(limit).map(Self.item)
            })
    }

    public func reverseGeocode(coordinate: MapCoordinate, limit: Int) async throws -> [ResolvedMapItem] {
        guard let request = MKReverseGeocodingRequest(location: coordinate.location) else {
            throw MapLocationSpec.invalid("coordinate")
        }
        return try await bounded(
            .place, cancel: { request.cancel() },
            operation: {
                try await request.mapItems.prefix(limit).map(Self.item)
            })
    }

    private static func item(_ item: MKMapItem) -> ResolvedMapItem {
        func text(_ raw: String?) -> String? {
            let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value == "" ? nil : value
        }
        let address = item.addressRepresentations
        let coordinate = item.location.coordinate
        let alternates = item.alternateIdentifiers.map(\.rawValue).sorted()
        let category = categories.first { $0.value == item.pointOfInterestCategory }?.key
        return ResolvedMapItem(
            id: item.identifier?.rawValue, name: text(item.name),
            coordinate: .init(lat: coordinate.latitude, lon: coordinate.longitude),
            shortAddress: text(item.address?.shortAddress), fullAddress: text(item.address?.fullAddress),
            cityName: text(address?.cityName), cityWithContext: text(address?.cityWithContext),
            regionName: text(address?.regionName), regionCode: address?.region?.identifier,
            category: category ?? item.pointOfInterestCategory?.rawValue, phone: text(item.phoneNumber),
            url: item.url?.absoluteString, timeZone: item.timeZone?.identifier,
            alternateIds: alternates.isEmpty ? nil : alternates
        )
    }
}

extension LiveMapKitBackend {
    private func routeRequest(
        _ origin: ResolvedMapItem, _ destination: ResolvedMapItem, _ mode: MapTransportMode,
        _ departure: Date?, _ arrival: Date?
    ) -> MKDirections.Request {
        let request = MKDirections.Request()
        request.source = MKMapItem(location: origin.coordinate.location, address: nil)
        request.destination = MKMapItem(location: destination.coordinate.location, address: nil)
        request.transportType = mode.transport
        request.departureDate = departure
        request.arrivalDate = arrival
        return request
    }

    // swiftlint:disable:next function_parameter_count
    public func directions(
        origin: ResolvedMapItem, destination: ResolvedMapItem, mode: MapTransportMode,
        alternatives: Bool, departureDate: Date?, arrivalDate: Date?
    ) async throws -> [MapDirectionsResult] {
        let request = routeRequest(origin, destination, mode, departureDate, arrivalDate)
        request.requestsAlternateRoutes = alternatives
        let directions = MKDirections(request: request)
        return try await bounded(
            .route, cancel: { directions.cancel() },
            operation: {
                try await directions.calculate().routes.map { route in
                    MapDirectionsResult(
                        mode: mode, origin: origin.endpoint, destination: destination.endpoint, name: route.name,
                        distanceMeters: Int(route.distance.rounded()),
                        expectedTravelSeconds: Int(route.expectedTravelTime.rounded()),
                        advisoryNotices: route.advisoryNotices.isEmpty ? nil : route.advisoryNotices,
                        steps: route.steps.map { step in
                            MapRouteStep(
                                instruction: step.instructions, distanceMeters: Int(step.distance.rounded()),
                                notice: step.notice,
                                transportType: MapTransportMode.allCases.first {
                                    $0.transport == step.transportType
                                }?.rawValue)
                        }
                    )
                }
            })
    }

    public func eta(
        origin: ResolvedMapItem, destination: ResolvedMapItem, mode: MapTransportMode,
        departureDate: Date?, arrivalDate: Date?
    ) async throws -> MapETA {
        let directions = MKDirections(request: routeRequest(origin, destination, mode, departureDate, arrivalDate))
        return try await bounded(
            .route, cancel: { directions.cancel() },
            operation: {
                let eta = try await directions.calculateETA()
                return MapETA(
                    mode: mode, origin: origin.endpoint, destination: destination.endpoint,
                    distanceMeters: Int(eta.distance.rounded()),
                    expectedTravelSeconds: Int(eta.expectedTravelTime.rounded()),
                    expectedDepartureDate: eta.expectedDepartureDate, expectedArrivalDate: eta.expectedArrivalDate)
            })
    }
}

extension LiveMapKitBackend {
    // swiftlint:disable:next function_parameter_count
    public func renderSnapshot(
        center: MapCoordinate, spanMeters: Double, width: Int, height: Int,
        scale: Int, style: MapSnapshotStyle
    ) async throws -> RenderedMapImage {
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(
            center: center.location.coordinate,
            latitudinalMeters: spanMeters, longitudinalMeters: spanMeters)
        let size = CGSize(width: width * scale, height: height * scale)
        options.size = size
        options.preferredConfiguration =
            switch style {
            case .standard: MKStandardMapConfiguration()
            case .hybrid: MKHybridMapConfiguration()
            case .imagery: MKImageryMapConfiguration()
            }
        let snapshotter = MKMapSnapshotter(options: options)
        return try await bounded(
            .render, cancel: { snapshotter.cancel() },
            operation: {
                try await Self.image(snapshotter.start().image, size: size, center: center)
            })
    }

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
            return RenderedMapImage(cgImage: original, widthPx: width, heightPx: height, coordinate: center)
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
        return RenderedMapImage(cgImage: scaled, widthPx: width, heightPx: height, coordinate: center)
    }
}
