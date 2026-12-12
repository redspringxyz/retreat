import Foundation
import NetworkExtension

/// Arms and disarms the real system-wide content filter configuration.
///
/// **Not covered by any automated test, and it cannot be.** Every call here
/// needs a signed system extension that a human has approved in System
/// Settings; `NEFilterManager` on an unsigned build fails before it does
/// anything. The testable part of arming is
/// ``FilterArmingPolicy`` — *when* to arm — which is why that lives in its own
/// type. This one only says *how*, and its correctness is established by the
/// manual checklist on the pull request and by the physical-Mac proofs in
/// issues #10–#13.
public struct NEFilterManagerConfiguration: FilterConfiguring {
    /// The bundle identifier of the `NEFilterDataProvider` system extension.
    /// Must match the RetreatFilter target's `PRODUCT_BUNDLE_IDENTIFIER` and
    /// the identifier the app names when it asks for activation
    /// (`SystemExtensionActivator.providerBundleIdentifier`).
    public let providerBundleIdentifier: String

    /// What System Settings shows next to the filter.
    public let localizedDescription: String

    public init(
        providerBundleIdentifier: String = "com.redspring.Retreat.filter",
        localizedDescription: String = "Retreat"
    ) {
        self.providerBundleIdentifier = providerBundleIdentifier
        self.localizedDescription = localizedDescription
    }

    public func apply(_ state: FilterArmingState) async throws {
        let manager = NEFilterManager.shared()
        try await manager.loadFromPreferences()
        let enabled = state == .armed

        if enabled {
            // Rebuilt from scratch every time rather than trusted from disk:
            // the configuration is the thing that decides whether traffic
            // reaches the provider at all, and reusing whatever was last saved
            // would let an edit made elsewhere quietly persist.
            let configuration = NEFilterProviderConfiguration()
            configuration.filterSockets = true
            configuration.filterPackets = false
            configuration.filterDataProviderBundleIdentifier = providerBundleIdentifier
            // The Scope itself is deliberately *not* carried in
            // `vendorConfiguration`: changing it there requires re-saving the
            // configuration, which reloads the filter and disturbs traffic
            // that has nothing to do with the change. Scope delivery is a file
            // the provider re-reads — see `FileEnforcementDirectiveStore`.
            manager.providerConfiguration = configuration
            manager.localizedDescription = localizedDescription
            // Firewall grade: Retreat blocks traffic rather than observing it,
            // and firewall-grade filters see flows before inspector-grade ones.
            manager.grade = .firewall
            manager.isEnabled = true
            // Saved unconditionally when arming, even if the configuration was
            // already enabled. Skipping the save when `isEnabled` already
            // matched would leave whatever was last written on disk in force —
            // including a configuration naming a different provider bundle —
            // which is the one thing rebuilding it above was meant to prevent.
            do {
                try await manager.saveToPreferences()
            } catch let error as NSError
                where error.domain == NEFilterErrorDomain
                && error.code == NEFilterManagerError.configurationPermissionDenied.rawValue
            {
                throw FilterConfigurationError.permissionDenied
            }
            return
        }

        // Disarming changes one flag, so there is nothing to write when it is
        // already off.
        guard manager.isEnabled else { return }
        manager.isEnabled = false
        try await manager.saveToPreferences()
    }

    /// Takes Retreat's filter configuration out of macOS altogether — the last
    /// privileged step of the supported uninstall (ADR 0001, story 61).
    ///
    /// Deliberately **not** on ``FilterConfiguring``. ``FilterArmingCoordinator``
    /// holds that protocol and must never be able to do this: arming and
    /// disarming are a running Commitment's business, and removing the
    /// configuration is the end of Retreat's presence on the Mac. The only
    /// caller is ``PrivilegedUninstall``, which refuses while a Commitment is
    /// active before it gets here.
    ///
    /// Ordinarily there is nothing left to do by the time this runs: the app
    /// deactivates the system extension first, and macOS takes the
    /// configuration with it. This is the sweep for the case where it did not,
    /// so System Settings is not left listing a filter with no provider behind
    /// it.
    public func removeFromPreferences() async throws {
        let manager = NEFilterManager.shared()
        try await manager.loadFromPreferences()
        try await manager.removeFromPreferences()
    }

    /// What macOS currently holds for Retreat's filter.
    ///
    /// **`extensionIsApproved` is inferred, and the inference is stated here
    /// rather than hidden.** A root daemon has no API that answers "is this
    /// system extension approved?" — `OSSystemExtensionManager` is the app's
    /// side of that, and `systemextensionsctl` is not a programming interface.
    /// What the daemon *can* establish is that macOS is holding a filter
    /// configuration that names Retreat's provider, which it will not do unless
    /// the extension was installed and the configuration saved. That is the
    /// strongest available evidence, and it is deliberately conservative: a
    /// configuration that is missing or names something else reports not
    /// approved, so the failure mode is refusing a Commitment Retreat could
    /// have enforced, never permitting one it cannot. Replacing the inference
    /// with a real approval signal belongs with the signed-build work on
    /// issue #21 and the health state machine in issue #9.
    ///
    /// **`filterConfigurationIsEnabled` says a preference is set, and macOS
    /// offers nothing stronger (issue #88).** The property was called
    /// `filterIsArmed`, and it read `NEFilterManager.isEnabled` — which is a
    /// stored preference, not a running filter. `nesessionmanager` starts the
    /// session after `saveToPreferences()` has already returned, and when it
    /// refuses one the configuration is left enabled: observed 2026-07-26, the
    /// daemon reported armed while the session was refused with "Content filter
    /// provider is not installed" and no provider process existed. The save
    /// reported no error, which is why a rejected session was reported as
    /// enforcement.
    ///
    /// Nothing in `NEFilterManager` or `NEFilterProviderConfiguration` answers
    /// "did a session start?". `NEFilterManager` has `isEnabled`,
    /// `providerConfiguration`, `localizedDescription`, `grade`, the three
    /// preference calls and `NEFilterConfigurationDidChangeNotification`;
    /// there is no session or connection object of the kind `NEVPNManager`
    /// exposes through `NEVPNConnection.status`, and
    /// `NEFilterProviderConfiguration` carries only the settings this type
    /// writes. So this reports what it can establish under a name that claims
    /// exactly that, and the evidence that a provider is really in the path
    /// stays where it was already gathered: ``EnforcementValidator``'s
    /// end-to-end check, which connects.
    public func inspect() async throws -> FilterPathReadiness {
        let manager = NEFilterManager.shared()
        try await manager.loadFromPreferences()
        let names =
            manager.providerConfiguration?.filterDataProviderBundleIdentifier
            == providerBundleIdentifier
        return FilterPathReadiness(
            extensionIsApproved: names,
            filterConfigurationIsEnabled: names && manager.isEnabled
                && manager.providerConfiguration?.filterSockets == true
                && manager.providerConfiguration?.filterPackets == false
                && manager.grade == .firewall
        )
    }

    public func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                for await _ in NotificationCenter.default.notifications(
                    named: .NEFilterConfigurationDidChange
                ) {
                    continuation.yield()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
