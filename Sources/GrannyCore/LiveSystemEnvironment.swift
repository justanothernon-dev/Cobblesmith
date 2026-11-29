import AppKit
import ApplicationServices
import Contacts
import Darwin
import Foundation
import PhoneNumberKit
import Security
import Synchronization

/// Live probes for the permission identity of the process running the command.
public struct LiveSystemEnvironment: SystemEnvironment {
    private let callerInteractiveTTYOverride: Bool?

    public init(callerInteractiveTTYOverride: Bool? = nil) {
        self.callerInteractiveTTYOverride = callerInteractiveTTYOverride
    }

    public var isInteractiveTTY: Bool {
        callerInteractiveTTYOverride ?? (isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0)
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
            permissions: PermissionSummary(
                contacts: LiveContactStore().authorizationStatus(),
                fullDiskAccess: Self.fullDiskAccess(),
                accessibility: AXIsProcessTrusted() ? .granted : .denied,
                automation: Self.automationAccess()
            ),
            phoneNumberMetadataReady: Self.phoneNumberMetadataReady(in: bundle),
            bundledSkills: Self.bundledSkills(in: appBundleURL)
        )
    }

    public func requestContactsAccess() throws -> ContactsAccessStatus {
        let store = CNContactStore()
        let completion = DispatchSemaphore(value: 0)
        let failure = Mutex<String?>(nil)
        // Contacts invokes the completion handler on an arbitrary queue.
        store.requestAccess(for: .contacts) { _, error in
            failure.withLock { $0 = error?.localizedDescription }
            completion.signal()
        }
        withExtendedLifetime(store) { completion.wait() }

        let status = LiveContactStore().authorizationStatus()
        if status == .notDetermined, let message = failure.withLock({ $0 }) {
            throw GrannyError(
                code: "contacts_authorization_failed",
                message: "Could not request Contacts access: \(message)",
                exitCode: .permissionOrGuardBlocked,
                missingPermission: "contacts",
                status: status.rawValue,
                remediation: "Review Contacts access in System Settings > Privacy & Security."
            )
        }
        return status
    }

    private static func fullDiskAccess() -> TCCGrantState {
        let home = FileManager.default.homeDirectoryForCurrentUser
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

    private static func automationAccess() -> TCCGrantState {
        guard var pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MobileSMS")
            .first?.processIdentifier else {
            return .onDemand
        }
        var target = AEAddressDesc()
        guard AECreateDesc(DescType(typeKernelProcessID), &pid, MemoryLayout<pid_t>.size, &target) == noErr else {
            return .unknown
        }
        defer { AEDisposeDesc(&target) }

        switch AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false) {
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

    private static func phoneNumberMetadataReady(in bundle: Bundle) -> Bool {
        // SwiftPM's Bundle.module traps when the resource bundle is absent.
        let roots = [bundle.resourceURL, bundle.bundleURL, bundle.executableURL?.deletingLastPathComponent()]
        for root in roots.compactMap({ $0 }) {
            let resourceURL = root.appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle")
            let resourceBundle = Bundle(url: resourceURL)
            guard let metadata = resourceBundle?.url(forResource: "PhoneNumberMetadata", withExtension: "json"),
                  let data = try? Data(contentsOf: metadata) else {
                continue
            }
            let utility = PhoneNumberUtility(metadataCallback: { data })
            return (try? utility.parse("+14155552671", withRegion: "US")) != nil
        }
        return false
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
