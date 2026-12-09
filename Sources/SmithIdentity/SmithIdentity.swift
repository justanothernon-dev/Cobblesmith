import Foundation
import PhoneNumberKit
@_exported import SmithCore

/// Loads PhoneNumberKit metadata from packaged `.app` and CLI locations without trapping on `Bundle.module`.
enum PhoneNumberMetadataLoader {
    static func makeUtility(
        in bundle: Bundle = .main,
        allowModuleFallback: Bool = true
    ) -> PhoneNumberUtility? {
        if let resourceBundle = LiveSystemEnvironment.phoneNumberMetadataBundle(in: bundle),
           let metadataURL = resourceBundle.url(forResource: "PhoneNumberMetadata", withExtension: "json"),
           let data = try? Data(contentsOf: metadataURL) {
            return PhoneNumberUtility(metadataCallback: { data })
        }
        return allowModuleFallback ? PhoneNumberUtility() : nil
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
