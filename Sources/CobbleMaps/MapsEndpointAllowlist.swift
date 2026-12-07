import Foundation
import SmithCore

/// The compiled list of HTTPS endpoints `CobbleMaps` may contact. No caller-supplied URL reaches the network.
public enum MapsEndpointAllowlist {
    public static let googleComputeRoutes = "https://routes.googleapis.com/directions/v2:computeRoutes"

    static let allowed: Set<String> = Set(
        MTAFeedCatalog.realtimeFeeds.map { MTAFeedCatalog.realtimeBase + $0 }
            + MTASystem.allCases.map { MTAFeedCatalog.staticBase + MTAFeedCatalog.staticArchive(for: $0) }
            + [googleComputeRoutes])

    /// Throws unless `url` is exactly one allowlisted endpoint: HTTPS, no credentials, port, query, or fragment.
    public static func validate(_ url: URL) throws {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
            url.query == nil, url.fragment == nil, allowed.contains(url.absoluteString)
        else { throw MapsTransitError.endpointRefused }
    }
}
