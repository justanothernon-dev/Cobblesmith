import AppKit
import ApplicationServices
import Darwin
import Foundation
import Security

/// Live probes for the permission identity of the process running the command.
public struct LiveSystemEnvironment: SystemEnvironment {
    private let callerInteractiveTTYOverride: Bool?

    public init(callerInteractiveTTYOverride: Bool? = nil) {
        self.callerInteractiveTTYOverride = callerInteractiveTTYOverride
    }

    public var isInteractiveTTY: Bool {
        callerInteractiveTTYOverride ?? (isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0)
    }

    @MainActor
    package static func activatePermissionHost() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        _ = NSApplication.shared
        NSRunningApplication.current.activate(options: [])
    }

    public func inspectSnapshot(executionMode: DoctorExecutionMode) -> SystemSnapshot {
        let bundle = Bundle.main
        let appBundleURL = bundle.bundleURL.pathExtension == "app" ? bundle.bundleURL : nil
        let signingURL = executionMode == .permissionHost ? appBundleURL ?? bundle.executableURL : bundle.executableURL
        let signature = Self.signature(at: signingURL)

        return SystemSnapshot(
            bundleIdentifier: bundle.bundleIdentifier,
            appBundlePath: appBundleURL?.path,
            executionMode: executionMode,
            signatureKind: signature.kind,
            signingIdentity: signature.identity,
            entitlements: signature.entitlements,
            permissions: PermissionSummary([
                "accessibility": AXIsProcessTrusted() ? TCCGrantState.granted.rawValue : TCCGrantState.denied.rawValue,
                "automation": automationAccess(bundleIdentifier: "com.apple.MobileSMS").rawValue,
                "fullDiskAccess": Self.fullDiskAccess().rawValue
            ]),
            phoneNumberMetadataReady: Self.phoneNumberMetadataReady(in: bundle),
            bundledSkills: Self.bundledSkills(in: appBundleURL)
        )
    }

    public func fullDiskAccessState(executionMode: DoctorExecutionMode) -> TCCGrantState {
        Self.fullDiskAccess()
    }

    public func requestContactsAccess() throws -> ContactsAccessStatus {
        throw SmithError(
            code: "contacts_authorization_unavailable",
            message: "Contacts authorization requires CobbleContactsDomain registration.",
            exitCode: .permissionOrGuardBlocked,
            missingPermission: "contacts",
            status: ContactsAccessStatus.notDetermined.rawValue,
            remediation: "Run cobble authorize from the cobble CLI."
        )
    }

    public func requestAccessibilityAccess() -> TCCGrantState {
        // Literal value of kAXTrustedCheckOptionPrompt, which Swift 6 imports as a shared mutable global.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options) ? .granted : .denied
    }

    public func automationAccess(bundleIdentifier: String) -> TCCGrantState {
        Self.determineAutomationAccess(bundleIdentifier: bundleIdentifier, askUserIfNeeded: false)
    }

    public func requestAutomationAccess(bundleIdentifier: String) -> TCCGrantState {
        Self.determineAutomationAccess(bundleIdentifier: bundleIdentifier, askUserIfNeeded: true)
    }

    private static func fullDiskAccess() -> TCCGrantState {
        let home = SmithPaths.homeDirectoryURL()
        let probes = ["Library/Messages/chat.db", "Library/Application Support/com.apple.TCC/TCC.db"]
        var sawDenial = false
        for path in probes {
            let descriptor = Darwin.open(home.appendingPathComponent(path).path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            if descriptor >= 0 {
                Darwin.close(descriptor)
                return .granted
            }
            if errno == EPERM || errno == EACCES {
                sawDenial = true
            }
        }
        return sawDenial ? .denied : .unknown
    }

    /// Apple Events can only be checked against a running target, so a closed app reports `.onDemand`.
    private static func determineAutomationAccess(
        bundleIdentifier: String, askUserIfNeeded: Bool
    ) -> TCCGrantState {
        guard var pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .first?.processIdentifier else {
            return .onDemand
        }
        var target = AEAddressDesc()
        guard AECreateDesc(DescType(typeKernelProcessID), &pid, MemoryLayout<pid_t>.size, &target) == noErr else {
            return .unknown
        }
        defer { AEDisposeDesc(&target) }

        switch AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, askUserIfNeeded) {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notDetermined
        case OSStatus(procNotFound): return .onDemand
        default: return .unknown
        }
    }

    private struct Signature {
        let kind: SignatureKind
        let identity: String?
        let entitlements: [String]
    }

    private static func signature(at url: URL?) -> Signature {
        var code: SecStaticCode?
        var rawInfo: CFDictionary?
        guard let url,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &rawInfo)
                == errSecSuccess,
              let info = rawInfo as? [String: Any] else {
            return Signature(kind: .unsigned, identity: nil, entitlements: [])
        }

        let entitlements = (info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]).keys.sorted()
        let flags = info[kSecCodeInfoFlags as String] as? UInt32 ?? 0
        if SecCodeSignatureFlags(rawValue: flags).contains(.adhoc) {
            return Signature(kind: .adhoc, identity: nil, entitlements: entitlements)
        }
        guard let certificate = (info[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first,
              let identity = SecCertificateCopySubjectSummary(certificate) as String? else {
            return Signature(kind: .unsigned, identity: nil, entitlements: entitlements)
        }
        return Signature(
            kind: identity.hasPrefix("Developer ID Application") ? .developerID : .localCertificate,
            identity: identity,
            entitlements: entitlements
        )
    }

    public static func phoneNumberMetadataBundle(in bundle: Bundle = .main) -> Bundle? {
        let bundleName = "PhoneNumberKit_PhoneNumberKit.bundle"
        let roots = [
            bundle.resourceURL,
            bundle.bundleURL,
            bundle.executableURL?.deletingLastPathComponent(),
            bundle.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        ]
        for root in roots.compactMap({ $0 }) {
            let resourceURL = root.appendingPathComponent(bundleName, isDirectory: true)
            guard let resourceBundle = Bundle(url: resourceURL),
                  resourceBundle.url(forResource: "PhoneNumberMetadata", withExtension: "json") != nil else {
                continue
            }
            return resourceBundle
        }
        return nil
    }

    package static func phoneNumberMetadataReady(in bundle: Bundle) -> Bool {
        guard let resourceBundle = phoneNumberMetadataBundle(in: bundle),
              let metadataURL = resourceBundle.url(forResource: "PhoneNumberMetadata", withExtension: "json"),
              let data = try? Data(contentsOf: metadataURL),
              !data.isEmpty,
              (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
            return false
        }
        if let probe = PhoneNumberMetadataProbeRegistry.probe {
            return probe(bundle)
        }
        return true
    }

    private static func bundledSkills(in appBundleURL: URL?) -> [String] {
        guard let skills = appBundleURL?.appendingPathComponent("Contents/Resources/skills", isDirectory: true),
              let entries = try? FileManager.default.contentsOfDirectory(
                at: skills,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }
        return entries.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        }.map(\.lastPathComponent).sorted()
    }
}
