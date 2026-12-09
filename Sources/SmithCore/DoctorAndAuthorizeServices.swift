import Foundation

/// Read-only diagnostic service backing `cobble doctor`.
public struct DoctorService: Sendable {
    private let environment: any SystemEnvironment
    private let registry: DomainRegistry

    public init(
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        registry: DomainRegistry = .shared
    ) {
        self.environment = environment
        self.registry = registry
    }

    /// `mlRuntime`, `mlListener` and `mlSemanticIndex` are what the caller already learned about an installed
    /// `cobble-ml`, its Model Listener and the Semantic Index file; the rest of the `ml` report is read from
    /// file presence alone, so a dormant Model Listener is never woken.
    public func evaluate(
        executionMode: DoctorExecutionMode, view: OutputView = .summary, mlRuntime: MLRuntimeObservation = .absent,
        mlListener: DoctorMLReport.Listener? = nil, mlSemanticIndex: DoctorMLReport.SemanticIndex? = nil
    ) throws -> DoctorReport {
        let snapshot = environment.inspectSnapshot(executionMode: executionMode)
        var permissions = snapshot.permissions
        let settingsTarget = executionMode == .permissionHost ? "Cobblesmith.app" : "the app that launched cobble"
        var remediations = permissions.baseManualSteps(for: settingsTarget, includeOnDemandAutomation: false)
        remediations.append(contentsOf: Self.snapshotRemediations(snapshot))

        let collected = collectDomainState(executionMode: executionMode, view: view, permissions: &permissions)
        remediations.append(contentsOf: collected.remediations)

        if !collected.probedKeys.contains("contacts"), permissions["contacts"] != nil {
            remediations.append(contentsOf: Self.contactsFallbackRemediations(
                status: permissions.contacts,
                settingsTarget: settingsTarget,
                executionMode: executionMode
            ))
        }

        let mlReport = DoctorMLReport.inspect(
            observation: mlRuntime, listener: mlListener, semanticIndex: mlSemanticIndex
        )
        remediations.append(contentsOf: mlReport.remediations)

        return DoctorReport(
            snapshot: snapshot,
            permissions: permissions,
            domainDiagnostics: collected.domainDiagnostics,
            mlRuntime: mlReport,
            healthy: collected.allProbesHealthy && remediations.isEmpty,
            remediations: remediations,
            view: view
        )
    }

    private struct CollectedDomainState {
        var allProbesHealthy = true
        var probedKeys: Set<String> = []
        var domainDiagnostics: [String: Data] = [:]
        var remediations: [String] = []
    }

    private func collectDomainState(
        executionMode: DoctorExecutionMode,
        view: OutputView,
        permissions: inout PermissionSummary
    ) -> CollectedDomainState {
        var state = CollectedDomainState()
        for descriptor in registry.allDescriptors() {
            for probe in descriptor.inspectPermissions(executionMode, environment) {
                permissions[probe.key] = probe.status
                state.probedKeys.insert(probe.key)
                if !probe.isHealthy { state.allProbesHealthy = false }
                state.remediations.append(contentsOf: probe.doctorRemediations)
            }
            guard let inspectDiagnostics = descriptor.inspectDiagnostics else { continue }
            for diagnostic in inspectDiagnostics(executionMode, environment, view) {
                if let payload = diagnostic.payload { state.domainDiagnostics[diagnostic.key] = payload }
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

    public func authorize(executionMode: DoctorExecutionMode) async throws -> AuthorizeReport {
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
            for outcome in try await authorize(executionMode, environment) {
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
            permissions: after,
            newlyGranted: Self.newlyGrantedKeys(before: before, after: after),
            prompted: Self.promptedDomainNames(from: prompted),
            manualSteps: manualSteps
        )
    }

    private static func newlyGrantedKeys(before: PermissionSummary, after: PermissionSummary) -> [String] {
        after.entries.compactMap { key, afterState in
            afterState == "granted" && before[key] != "granted" ? key : nil
        }.sorted()
    }

    private static func promptedDomainNames(from prompted: [String: Bool]) -> [String] {
        let suffix = "Prompted"
        return Array(Set(prompted.compactMap { key, wasPrompted -> String? in
            guard wasPrompted else { return nil }
            return key.hasSuffix(suffix) ? String(key.dropLast(suffix.count)) : key
        })).sorted()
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
