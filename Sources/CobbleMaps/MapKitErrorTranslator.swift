import CGeoServices
import MapKit
import SmithCore

enum MapKitErrorTranslator {
    enum Context { case place, route, render }

    static let timeout = SmithError(
        code: "maps_timeout", message: "Apple Maps exceeded the request deadline.",
        exitCode: .runtimeOrUncertainFailure, retrySafe: true)
    static let placeMissing = SmithError(
        code: "place_not_found", message: "No matching place.", exitCode: .notFound)
    static let routeMissing = SmithError(
        code: "route_not_found", message: "No feasible route.", exitCode: .notFound)
    static let stationMissing = SmithError(
        code: "stop_not_found", message: "Place is not a transit station with departure data.", exitCode: .notFound)
    static let transitStepsUnavailable = SmithError(
        code: "transit_steps_unavailable",
        message: "Use cobble maps transit for directions or cobble maps eta --mode transit for travel time.",
        exitCode: .usageError)
    static let sceneMissing = SmithError(
        code: "look_around_unavailable", message: "No Look Around scene here.",
        exitCode: .notFound)
    static let renderFailed = SmithError(
        code: "maps_render_unavailable", message: "Map imagery could not be rendered.",
        exitCode: .runtimeOrUncertainFailure)
    static let unavailable = SmithError(
        code: "maps_unavailable", message: "Apple Maps could not complete the request.",
        exitCode: .runtimeOrUncertainFailure, retrySafe: true)
    private static let throttled = SmithError(
        code: "maps_throttled", message: "Apple Maps is throttling requests.",
        exitCode: .runtimeOrUncertainFailure, retrySafe: true)
    private static let bridgeUnavailable = SmithError(
        code: "capability_unavailable", message: "Apple Maps transit is unavailable.",
        exitCode: .runtimeOrUncertainFailure)

    static func translate(_ error: any Error, context: Context) -> SmithError {
        if let smith = error as? SmithError { return smith }
        if let network = error as? URLError { return network.code == .timedOut ? timeout : unavailable }
        switch (error as? MKError)?.code {
        case .loadingThrottled: return throttled
        case .serverFailure: return unavailable
        case .placemarkNotFound: return placeMissing
        case .directionsNotFound: return routeMissing
        default: return context == .render ? renderFailed : unavailable
        }
    }

    static func translateBridge(_ error: any Error) -> SmithError {
        let nsError = error as NSError
        switch (error as? CGSError)?.code {
        case .selectorUnavailable, .signatureMismatch:
            let detail = nsError.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return SmithError(
                code: bridgeUnavailable.code,
                message: detail.isEmpty ? bridgeUnavailable.message : detail,
                exitCode: bridgeUnavailable.exitCode,
                remediation: bridgeUnavailable.remediation,
                retrySafe: false
            )
        case .exceptionCaught: return bridgeUnavailable
        case .throttled: return throttled
        case .routeNotFound: return routeMissing
        default: return unavailable
        }
    }
}
