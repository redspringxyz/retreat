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

    public func setEnabled(_ enabled: Bool) async throws {
        let manager = NEFilterManager.shared()
        try await manager.loadFromPreferences()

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
        }

        guard manager.isEnabled != enabled else { return }
        manager.isEnabled = enabled
        try await manager.saveToPreferences()
    }
}
