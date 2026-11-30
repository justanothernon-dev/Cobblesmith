import AppKit
import ApplicationServices
import Contacts
import Darwin
import EventKit
import Foundation
import PhoneNumberKit
import Photos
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
            permissions: PermissionSummary(
                contacts: LiveContactStore().authorizationStatus(),
                calendars: Self.calendarsAuthorizationStatus(),
                reminders: Self.remindersAuthorizationStatus(),
                photos: Self.photosAuthorizationStatus(),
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

    package static func calendarsAuthorizationStatus() -> CalendarsAccessStatus {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .writeOnly: .writeOnly
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .restricted
        }
    }

    // Reminders authorization mapping adapted from openclaw/remindctl (MIT).
    package static func remindersAuthorizationStatus() -> RemindersAccessStatus {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: .granted
        case .writeOnly: .writeOnly
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .restricted
        }
    }

    public func requestCalendarsAccess() throws -> CalendarsAccessStatus {
        let failed = Self.requestEventKitAccess { $0.requestFullAccessToEvents(completion: $1) }
        let status = Self.calendarsAuthorizationStatus()
        if status == .notDetermined, failed {
            throw GrannyError(
                code: "calendars_authorization_failed",
                message: "Could not request Calendars full access.",
                exitCode: .permissionOrGuardBlocked,
                missingPermission: "calendars",
                status: status.rawValue,
                remediation: "Review Calendars Full Access in System Settings > Privacy & Security."
            )
        }
        return status
    }

    public func requestRemindersAccess() throws -> RemindersAccessStatus {
        let failed = Self.requestEventKitAccess { $0.requestFullAccessToReminders(completion: $1) }
        let status = Self.remindersAuthorizationStatus()
        if status == .notDetermined, failed {
            throw GrannyError(
                code: "reminders_authorization_failed", message: "Could not request Reminders full access.",
                exitCode: .permissionOrGuardBlocked, missingPermission: "reminders", status: status.rawValue,
                remediation: "Review Full Access in System Settings > Privacy & Security > Reminders."
            )
        }
        return status
    }

    private static func requestEventKitAccess(
        _ request: (EKEventStore, @escaping @Sendable (Bool, (any Error)?) -> Void) -> Void
    ) -> Bool {
        let store = EKEventStore()
        let completion = DispatchSemaphore(value: 0)
        let failed = Mutex(false)
        request(store) { _, error in
            failed.withLock { $0 = error != nil }
            completion.signal()
        }
        withExtendedLifetime(store) { completion.wait() }
        return failed.withLock { $0 }
    }

    public func requestAccessibilityAccess() -> TCCGrantState {
        // Literal value of kAXTrustedCheckOptionPrompt, which Swift 6 imports as a shared mutable global.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options) ? .granted : .denied
    }

    public func requestPhotosAccess() throws -> PhotosAccessStatus {
        let completion = DispatchSemaphore(value: 0)
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in completion.signal() }
        completion.wait()
        return Self.photosAuthorizationStatus()
    }

    private static func photosAuthorizationStatus() -> PhotosAccessStatus {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .authorized: return .granted
        case .limited: return .limited
        case .restricted: return .restricted
        case .denied, .notDetermined:
            if PHPhotoLibrary.authorizationStatus(for: .addOnly) == .authorized { return .addOnly }
            return status == .denied ? .denied : .notDetermined
        @unknown default: return .restricted
        }
    }

    private static func fullDiskAccess() -> TCCGrantState {
        let home = GrannyPaths.homeDirectoryURL()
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
        GrannyCore.canParseSamplePhoneNumber("+14155552671", in: bundle, allowModuleFallback: false) != nil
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
