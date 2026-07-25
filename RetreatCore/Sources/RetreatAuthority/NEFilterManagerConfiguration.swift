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
            try await manager.saveToPreferences()
            return
        }

        // Disarming changes one flag, so there is nothing to write when it is
        // already off.
        guard manager.isEnabled else { return }
        manager.isEnabled = false
        try await manager.saveToPreferences()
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
    public func inspect() async throws -> FilterPathReadiness {
        let manager = NEFilterManager.shared()
        try await manager.loadFromPreferences()
        let names =
            manager.providerConfiguration?.filterDataProviderBundleIdentifier
            == providerBundleIdentifier
        return FilterPathReadiness(
            extensionIsApproved: names,
            filterIsArmed: names && manager.isEnabled
        )
    }
}
