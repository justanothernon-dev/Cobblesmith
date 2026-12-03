import Foundation
import PhoneNumberKit
@_exported import SmithPrimitives

/// Loads PhoneNumberKit metadata from packaged `.app` and CLI locations without trapping on `Bundle.module`.
enum PhoneNumberMetadataLoader {
    private static let bundleName = "PhoneNumberKit_PhoneNumberKit.bundle"

    static func makeUtility(
        in bundle: Bundle = .main,
        allowModuleFallback: Bool = true
    ) -> PhoneNumberUtility? {
        let roots = [
            bundle.resourceURL,
            bundle.bundleURL,
            bundle.executableURL?.deletingLastPathComponent(),
            bundle.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        ]
        for root in roots.compactMap({ $0 }) {
            let resourceURL = root.appendingPathComponent(bundleName, isDirectory: true)
            guard let resourceBundle = Bundle(url: resourceURL),
                  let metadataURL = resourceBundle.url(forResource: "PhoneNumberMetadata", withExtension: "json"),
                  let data = try? Data(contentsOf: metadataURL) else {
                continue
            }
            return PhoneNumberUtility(metadataCallback: { data })
        }
        guard allowModuleFallback else {
            return nil
        }
        return PhoneNumberUtility()
    }
}

/// Contact Resolution and phone Handle normalization module.
public enum SmithIdentity {
    /// Parses a raw phone number and formats it to E.164 using PhoneNumberKit.
    public static func canParseSamplePhoneNumber(
        _ rawNumber: String,
        in bundle: Bundle = .main,
        allowModuleFallback: Bool = true
    ) -> String? {
        guard let utility = PhoneNumberMetadataLoader.makeUtility(
            in: bundle,
            allowModuleFallback: allowModuleFallback
        ),
        let parsed = try? utility.parse(rawNumber, withRegion: "US") else {
            return nil
        }
        return utility.format(parsed, toType: .e164)
    }
}
