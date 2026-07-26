import Foundation
import ServiceManagement

/// Registers and inspects the root launch daemon that owns Commitment state.
///
/// Retreat is distributed directly (ADR 0008), so the app registers its own
/// daemon with `SMAppService` and the user approves it in System Settings.
/// The *approval experience* — live-detected checklist, deep link, denied and
/// stuck recovery — belongs to onboarding (ticket 0012, `BackgroundItemApproving`
/// in the app target, which polls ``state`` because `SMAppService` has no change
/// notification); this type is only the mechanism it drives, plus the state it
/// needs to report.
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

    // Deliberately absent: unregistration. Removing enforcement components is
    // the supported uninstaller's job, and it must refuse while a Commitment is
    // active (story 61) — so that call belongs behind that refusal, not in the
    // module every presentation process links.
    //
    // Ticket 0016 put it in the app target, in `SMAppServiceDaemonUnregistration`,
    // reachable only through `UninstallCoordinator`, which asks
    // ``UninstallGate`` on both sides of its confirmation. The privileged half
    // of the same uninstall asks again as root — see `docs/distribution.md`.
}
