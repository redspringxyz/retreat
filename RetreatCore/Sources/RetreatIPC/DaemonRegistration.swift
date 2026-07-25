import Foundation
import ServiceManagement

/// Registers and inspects the root launch daemon that owns Commitment state.
///
/// Retreat is distributed directly (ADR 0008), so the app registers its own
/// daemon with `SMAppService` and the user approves it in System Settings.
/// The *approval experience* — live-detected checklist, deep link, denied and
/// stuck recovery — is the onboarding ticket's problem (0012); this type is
/// only the mechanism it drives, plus the state it needs to report.
///
/// Enforcement independence follows from this being a **daemon**, not an agent:
/// it runs as root outside any login session, so quitting the UI, logging out,
/// or restarting cannot weaken an active Commitment (ADR 0013, stories 55–59).
public enum DaemonRegistration {
    /// The launchd property list embedded at
    /// `Contents/Library/LaunchDaemons/` in the app bundle. `SMAppService`
    /// identifies the daemon by this file name.
    public static var plistName: String { "\(RetreatDaemonService.launchDaemonLabel).plist" }

    public static var service: SMAppService {
        SMAppService.daemon(plistName: plistName)
    }

    /// Where the daemon stands with the system right now.
    public enum State: Hashable, Sendable {
        /// Registered, approved, and ready to launch on demand.
        case enabled

        /// Registered, but not approved yet — or turned off afterwards in
        /// System Settings. Onboarding sends the user there (ADR 0014 gate,
        /// ui-spec §6). A user-disabled background service is an Apple-
        /// supported control, so it sits inside the platform tension ADR 0001
        /// names: enforcement health must report it honestly rather than claim
        /// protection it does not have.
        case awaitingApproval

        /// Not registered on this Mac.
        case notRegistered

        /// The system cannot find the registration — commonly the app running
        /// from somewhere other than `/Applications`, or an app bundle missing
        /// the embedded launchd property list.
        case notFound

        init(_ status: SMAppService.Status) {
            switch status {
            case .enabled: self = .enabled
            case .requiresApproval: self = .awaitingApproval
            case .notRegistered: self = .notRegistered
            case .notFound: self = .notFound
            @unknown default: self = .notFound
            }
        }
    }

    public static var state: State {
        State(service.status)
    }

    /// Registers the daemon. The user must then approve it in System Settings;
    /// ``state`` reports ``State/awaitingApproval`` until they do.
    public static func register() throws {
        try service.register()
    }

    /// Unregisters the daemon.
    ///
    /// This is **not** a way to weaken a Commitment: it is the supported
    /// uninstall path, and the uninstaller must refuse to run while a
    /// Commitment is active (story 61). That refusal lives in the uninstaller
    /// (ticket 0016) and is checked against the daemon's own status — never by
    /// asking the daemon to stand down.
    public static func unregister() async throws {
        try await service.unregister()
    }

    /// Opens the System Settings pane where the user approves or re-enables
    /// login items and background services.
    public static func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
