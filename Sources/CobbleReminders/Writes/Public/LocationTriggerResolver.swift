// Adapted from RemCTL, MIT License.
// Copyright (c) 2026 RemCTL contributors
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software, subject to the
// conditions of the MIT License: the above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.

import MapKit
import Foundation
import SmithCore

/// Phase 0 checks every location trigger passes before any geocoder or store call.
enum LocationInputGuard {
    static let personalLabels: Set<String> = ["home", "work", "office", "gym", "school"]

    /// Returns the geocoder query (address or title), or nil when explicit coordinates were supplied.
    @discardableResult
    static func validate(_ input: ReminderLocationInput) throws -> String? {
        _ = try proximity(input.proximity)
        if let radius = input.radiusMeters, !(radius > 0 && radius <= 100_000) {
            throw invalid("Location radius must be between 1 and 100000 meters.")
        }
        switch (input.latitude, input.longitude) {
        case let (.some(latitude), .some(longitude)):
            guard (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude) else {
                throw invalid("Latitude must be within -90...90 and longitude within -180...180.")
            }
            return nil
        case (.none, .none):
            break
        default:
            throw invalid("Pass both latitude and longitude, or a street address.")
        }
        let query = (input.address ?? input.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw invalid("A location trigger needs a street address or coordinates.") }
        guard !personalLabels.contains(query.lowercased()) else {
            throw invalid("'\(query)' is a personal label, not an address Apple Maps can place.")
        }
        return query
    }

    static func proximity(_ raw: String?) throws -> String {
        switch raw?.lowercased() {
        case nil, "arriving", "arrive", "enter":
            return "arriving"
        case "leaving", "leave", "exit":
            return "leaving"
        default:
            throw invalid("Proximity must be arriving or leaving.")
        }
    }

    static func invalid(_ message: String) -> SmithError {
        SmithError(
            code: "invalid_location",
            message: message,
            exitCode: .usageError,
            hint: "Use a street address such as '350 5th Ave, New York, NY' or explicit latitude and longitude."
        )
    }
}

/// Resolves only street-level matches, with a ten-second default deadline.
public struct LiveLocationTriggerResolver: RemindersGeocoder {
    private let timeout: Duration

    public init(timeout: Duration = .seconds(10)) {
        self.timeout = timeout
    }

    @MainActor
    public func resolveGeofence(_ input: ReminderLocationInput) async throws -> ResolvedGeofence {
        let proximity = try LocationInputGuard.proximity(input.proximity)
        let radius = input.radiusMeters ?? 100
        guard let query = try LocationInputGuard.validate(input) else {
            return ResolvedGeofence(
                title: input.title ?? input.address ?? "Location", formattedAddress: input.address,
                latitude: input.latitude ?? 0, longitude: input.longitude ?? 0,
                radiusMeters: radius, proximity: proximity
            )
        }
        guard let request = MKGeocodingRequest(addressString: query) else {
            throw LocationInputGuard.invalid("Enter a street address.")
        }
        let timeoutError = SmithError(
            code: "geocode_timeout", message: "Apple's geocoder did not answer within the time limit.",
            exitCode: .runtimeOrUncertainFailure, retrySafe: true
        )
        let cancel: @MainActor @Sendable () -> Void = { request.cancel() }
        return try await AsyncTimeout.withTimeout(after: timeout, timeoutError: timeoutError, onCancel: {
            Task { @MainActor in cancel() }
        }, operation: { @MainActor in
            let items: [MKMapItem]
            do {
                items = try await request.mapItems
            } catch {
                throw Self.translate(error)
            }
            guard let item = items.first else { throw LocationInputGuard.invalid("No street address matched.") }
            let short = item.address?.shortAddress
            let full = item.addressRepresentations?.fullAddress(includingRegion: false, singleLine: true)
                ?? item.address?.fullAddress
            guard Self.isStreetLevel(firstSegment: short?.components(separatedBy: ",").first, shortAddress: short,
                                     fullLine: full, cityName: item.addressRepresentations?.cityName,
                                     regionName: item.addressRepresentations?.regionName) else {
                throw LocationInputGuard.invalid("The location did not resolve to a street address.")
            }
            return ResolvedGeofence(
                title: input.title ?? query, formattedAddress: full,
                latitude: item.location.coordinate.latitude, longitude: item.location.coordinate.longitude,
                radiusMeters: radius, proximity: proximity
            )
        })
    }

    static func isStreetLevel(
        firstSegment: String?, shortAddress: String?, fullLine: String?, cityName: String?, regionName: String?
    ) -> Bool {
        func normalized(_ value: String?) -> String? {
            let text = value?.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
            return text == "" ? nil : text
        }
        guard let first = normalized(firstSegment), let full = normalized(fullLine) else { return false }
        if let city = normalized(cityName), city == first || city == normalized(shortAddress) { return false }
        return first != normalized(regionName) && full.hasPrefix(first + ",")
    }

    private static func translate(_ error: any Error) -> SmithError {
        switch (error as? MKError)?.code {
        case .placemarkNotFound:
            return LocationInputGuard.invalid("No street address matched that location.")
        case .loadingThrottled, .serverFailure:
            break
        default:
            if !(error is URLError) {
                return SmithError(code: "geocode_failed", message: "Apple could not geocode that address.",
                                  exitCode: .runtimeOrUncertainFailure, retrySafe: true)
            }
        }
        return SmithError(code: "geocode_unavailable", message: "Apple's geocoder could not be reached.",
                          exitCode: .runtimeOrUncertainFailure, retrySafe: true)
    }
}
