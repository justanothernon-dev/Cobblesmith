import Foundation
import PhoneNumberKit

enum GrannyBuildMetadata {
    /// Release packaging can replace this value with the git commit SHA before building.
    static let embeddedCommit: String? = nil
}

/// Shared foundation for GrannySwift commands and domain modules.
public enum GrannyCore {
    public static let version = "0.1.0"

    public static var buildCommit: String {
        if let embedded = GrannyBuildMetadata.embeddedCommit?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !embedded.isEmpty {
            return embedded
        }
        if let envCommit = ProcessInfo.processInfo.environment["GRANNY_BUILD_COMMIT"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envCommit.isEmpty {
            return envCommit
        }
        return "dev"
    }

    /// Parses a raw phone number and formats it to E.164 using PhoneNumberKit.
    public static func canParseSamplePhoneNumber(_ rawNumber: String) -> String? {
        let utility = PhoneNumberUtility()
        guard let parsed = try? utility.parse(rawNumber) else {
            return nil
        }
        return utility.format(parsed, toType: .e164)
    }
}
