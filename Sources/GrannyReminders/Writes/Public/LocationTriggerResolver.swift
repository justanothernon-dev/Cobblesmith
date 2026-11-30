// Adapted from RemCTL, MIT License.
// Copyright (c) 2026 RemCTL contributors
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software, subject to the
// conditions of the MIT License: the above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.

import CoreLocation
import Foundation
import GrannyCore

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

    static func invalid(_ message: String) -> GrannyError {
        GrannyError(
            code: "invalid_location",
            message: message,
            exitCode: .usageError,
            hint: "Use a street address such as '350 5th Ave, New York, NY' or explicit latitude and longitude."
        )
    }
}

/// Production geocoder: Apple's `CLGeocoder`, bounded to 10 seconds, accepting only street-level matches.
public struct LiveLocationTriggerResolver: RemindersGeocoder {
    private struct Placemark: Sendable {
        let latitude: Double
        let longitude: Double
        let thoroughfare: String?
        let subThoroughfare: String?
        let formattedAddress: String?
    }

    private final class GeocoderBox: @unchecked Sendable {
        let geocoder = CLGeocoder()
    }

    private let timeout: Duration

    public init(timeout: Duration = .seconds(10)) {
        self.timeout = timeout
    }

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
        let placemark = try await geocode(query)
        guard placemark.thoroughfare != nil || placemark.subThoroughfare != nil else {
            throw LocationInputGuard.invalid("'\(query)' matched only a city or region, not a street address.")
        }
        return ResolvedGeofence(
            title: input.title ?? query, formattedAddress: placemark.formattedAddress,
            latitude: placemark.latitude, longitude: placemark.longitude,
            radiusMeters: radius, proximity: proximity
        )
    }

    private func geocode(_ query: String) async throws -> Placemark {
        let box = GeocoderBox()
        let timeoutError = GrannyError(
            code: "geocode_timeout", message: "Apple's geocoder did not answer within the time limit.",
            exitCode: .runtimeOrUncertainFailure, retrySafe: true
        )
        let matches: [Placemark] = try await AsyncTimeout.withTimeout(
            after: timeout, timeoutError: timeoutError
        ) { completion in
            box.geocoder.geocodeAddressString(query) { placemarks, error in
                if let error {
                    completion.resume(throwing: Self.translate(error))
                } else {
                    completion.resume(returning: (placemarks ?? []).compactMap(Self.payload))
                }
            }
            return { box.geocoder.cancelGeocode() }
        }
        guard let first = matches.first else {
            throw LocationInputGuard.invalid("No street address matched '\(query)'.")
        }
        return first
    }

    private static func payload(_ placemark: CLPlacemark) -> Placemark? {
        guard let location = placemark.location else { return nil }
        func nonEmpty(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        let street = [placemark.subThoroughfare, placemark.thoroughfare].compactMap(nonEmpty).joined(separator: " ")
        let address = [nonEmpty(street), placemark.locality, placemark.administrativeArea, placemark.postalCode]
            .compactMap(nonEmpty)
        return Placemark(
            latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
            thoroughfare: nonEmpty(placemark.thoroughfare), subThoroughfare: nonEmpty(placemark.subThoroughfare),
            formattedAddress: address.isEmpty ? nil : address.joined(separator: ", ")
        )
    }

    private static func translate(_ error: any Error) -> GrannyError {
        switch (error as? CLError)?.code {
        case .geocodeFoundNoResult?, .geocodeFoundPartialResult?:
            return LocationInputGuard.invalid("No street address matched that location.")
        case .network?:
            return GrannyError(code: "geocode_unavailable", message: "Apple's geocoder could not be reached.",
                               exitCode: .runtimeOrUncertainFailure, retrySafe: true)
        default:
            return GrannyError(code: "geocode_failed", message: "Geocoding failed: \(error.localizedDescription)",
                               exitCode: .runtimeOrUncertainFailure, retrySafe: true)
        }
    }
}
