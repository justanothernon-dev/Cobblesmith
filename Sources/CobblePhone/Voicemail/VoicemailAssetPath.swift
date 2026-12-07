import Darwin
import Foundation
import SmithCore

/// Resolves and opens local Voicemail audio assets inside `Data Store/Assets` via `O_NOFOLLOW` without parsing media.
public enum VoicemailAssetPath {
    public static let allowedExtensions: Set<String> = ["amr", "m4a", "mov"]
    public static let maxAssetBytes: Int64 = 104_857_600
    public static let streamChunkBytes = 65_536
}
