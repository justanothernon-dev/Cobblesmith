import Foundation

/// Read-only diagnostic service backing `cobble doctor`.
public struct DoctorService: Sendable {
    private let environment: any SystemEnvironment
    private let registry: DomainRegistry
    private let orphanedMessagesProvider: (@Sendable () -> [Int32])?

    public init(
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        registry: DomainRegistry = .shared,
        orphanedMessagesProvider: (@Sendable () -> [Int32])? = nil
    ) {
        self.environment = environment
        self.registry = registry
        self.orphanedMessagesProvider = orphanedMessagesProvider
    }

    public func evaluate(executionMode: DoctorExecutionMode) throws -> DoctorReport {
        let snapshot = environment.inspectSnapshot(executionMode: executionMode)
        var permissions = snapshot.permissions
        let settingsTarget = executionMode == .permissionHost ? "Cobblesmith.app" : "the app that launched cobble"
        var remediations = permissions.baseManualSteps(for: settingsTarget, includeOnDemandAutomation: false)
        remediations.append(contentsOf: Self.snapshotRemediations(snapshot))

        let collected = collectDomainState(executionMode: executionMode, permissions: &permissions)
        remediations.append(contentsOf: collected.remediations)

        if !collected.probedKeys.contains("contacts"), permissions["contacts"] != nil {
            remediations.append(contentsOf: Self.contactsFallbackRemediations(
                status: permissions.contacts,
                settingsTarget: settingsTarget,
                executionMode: executionMode
            ))
        }

        let sortedOrphans = Array(collected.orphanedPIDs).sorted()
        remediations.append(contentsOf: Self.orphanRemediations(sortedOrphans))

        return DoctorReport(
            snapshot: snapshot,
            permissions: permissions,
            domainDiagnostics: collected.domainDiagnostics,
            orphanedMessagesPids: sortedOrphans,
            healthy: collected.allProbesHealthy && remediations.isEmpty,
            remediations: remediations
        )
    }

    private struct CollectedDomainState {
        var allProbesHealthy = true
        var probedKeys: Set<String> = []
        var domainDiagnostics: [String: Data] = [:]
        var orphanedPIDs: Set<Int32> = []
        var remediations: [String] = []
    }

    private func collectDomainState(
        executionMode: DoctorExecutionMode,
        permissions: inout PermissionSummary
    ) -> CollectedDomainState {
        var state = CollectedDomainState(orphanedPIDs: Set(orphanedMessagesProvider?() ?? []))
        for descriptor in registry.allDescriptors() {
            for probe in descriptor.inspectPermissions(executionMode, environment) {
                permissions[probe.key] = probe.status
                state.probedKeys.insert(probe.key)
                if !probe.isHealthy { state.allProbesHealthy = false }
                state.remediations.append(contentsOf: probe.doctorRemediations)
            }
            guard let inspectDiagnostics = descriptor.inspectDiagnostics else { continue }
            for diagnostic in inspectDiagnostics(executionMode, environment) {
                if diagnostic.key == "orphanedMessagesPids",
                   let payload = diagnostic.payload,
                   let decoded = try? JSONDecoder().decode([Int32].self, from: payload) {
                    state.orphanedPIDs.formUnion(decoded)
                } else if let payload = diagnostic.payload {
                    state.domainDiagnostics[diagnostic.key] = payload
                }
                state.remediations.append(contentsOf: diagnostic.remediations)
            }
        }
        return state
    }

    private static func snapshotRemediations(_ snapshot: SystemSnapshot) -> [String] {
        var steps: [String] = []
        if snapshot.signatureKind == .unsigned || snapshot.signatureKind == .adhoc {
            steps.append("Install Cobblesmith.app signed with a persistent code-signing certificate.")
        }
        if !snapshot.phoneNumberMetadataReady {
            steps.append("Reinstall cobble with its PhoneNumberKit metadata bundle.")
        }
        return steps
    }

    private static func orphanRemediations(_ sortedOrphans: [Int32]) -> [String] {
        guard !sortedOrphans.isEmpty else { return [] }
        let list = sortedOrphans.map(String.init).joined(separator: ", ")
        let noun = sortedOrphans.count == 1 ? "process" : "processes"
        return ["Found orphaned hidden Messages \(noun) (PID \(list)). Run cobble stop-host to reclaim."]
    }

    private static func contactsFallbackRemediations(
        status: ContactsAccessStatus,
        settingsTarget: String,
        executionMode: DoctorExecutionMode
    ) -> [String] {
        switch status {
        case .granted:
            return []
        case .notDetermined:
            let command = executionMode == .direct ? "cobble authorize --direct" : "cobble authorize"
            return ["Run \(command) in an interactive terminal to request Contacts access."]
        case .denied, .restricted:
            return ["Review Contacts access for \(settingsTarget) in System Settings > Privacy & Security."]
        }
    }
}

/// Interactive onboarding service backing `cobble authorize`.
public struct AuthorizeService: Sendable {
    private let environment: any SystemEnvironment
    private let registry: DomainRegistry

    public init(
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        registry: DomainRegistry = .shared
    ) {
        self.environment = environment
        self.registry = registry
    }

    /// Call before dispatch as well as in the process that requests privacy grants.
    public func requireInteractiveTTY() throws {
        guard environment.isInteractiveTTY else {
            throw SmithError(
                code: "interactive_tty_required",
                message: "Authorizing permissions requires an interactive terminal.",
                exitCode: .permissionOrGuardBlocked,
                remediation: "Run cobble authorize directly in an interactive terminal session."
            )
        }
    }

    public func authorize(executionMode: DoctorExecutionMode) throws -> AuthorizeReport {
        try requireInteractiveTTY()
        let descriptors = registry.allDescriptors()
        var before = environment.inspectSnapshot(executionMode: executionMode).permissions
        for descriptor in descriptors {
            for probe in descriptor.inspectPermissions(executionMode, environment) {
                before[probe.key] = probe.status
            }
        }

        var prompted: [String: Bool] = [:]
        for descriptor in descriptors {
            guard let authorize = descriptor.authorizePermissions else { continue }
            for outcome in try authorize(executionMode, environment) {
                prompted[outcome.promptedKey] = outcome.wasPrompted
            }
        }

        if prompted["contactsPrompted"] == nil, before["contacts"] != nil {
            let contactsPrompted = before.contacts == .notDetermined
            if contactsPrompted {
                _ = try environment.requestContactsAccess()
            }
            prompted["contactsPrompted"] = contactsPrompted
        }

        let accessibilityPrompted = before.accessibility != .granted
        if accessibilityPrompted {
            _ = environment.requestAccessibilityAccess()
        }
        prompted["accessibilityPrompted"] = accessibilityPrompted

        var after = environment.inspectSnapshot(executionMode: executionMode).permissions
        var manualSteps: [String] = []
        for descriptor in descriptors {
            for probe in descriptor.inspectPermissions(executionMode, environment) {
                after[probe.key] = probe.status
                manualSteps.append(contentsOf: probe.manualAuthorizeSteps)
            }
        }

        let settingsTarget = executionMode == .permissionHost ? "Cobblesmith.app" : "the app that launched cobble"
        manualSteps.append(contentsOf: after.baseManualSteps(for: settingsTarget, includeOnDemandAutomation: true))

        return AuthorizeReport(
            before: before,
            after: after,
            prompted: prompted,
            manualSteps: manualSteps
        )
    }
}

private extension PermissionSummary {
    func baseManualSteps(
        for settingsTarget: String,
        includeOnDemandAutomation: Bool
    ) -> [String] {
        let settings = "System Settings > Privacy & Security"
        var steps: [String] = []
        if fullDiskAccess != .granted {
            steps.append("Add or enable \(settingsTarget) in \(settings) > Full Disk Access.")
        }
        if accessibility != .granted {
            steps.append("Add or enable \(settingsTarget) in \(settings) > Accessibility.")
        }
        let automationUnused = automation == .onDemand || automation == .notDetermined
        if automation != .granted && (includeOnDemandAutomation || !automationUnused) {
            steps.append("In \(settings) > Automation, allow \(settingsTarget) to control Messages when listed.")
        }
        return steps
    }
}
