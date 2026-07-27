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

    /// The program *this bundle's* launchd job names, as an absolute URL, or
    /// `nil` when the bundle carries no readable job.
    ///
    /// `SMAppService` resolves the job's `BundleProgram` relative to the
    /// containing app bundle (issue #82 moved it through the daemon's wrapper),
    /// so this one string is what launchd would exec for a record that names
    /// this copy of Retreat.
    ///
    /// **What this cannot see.** The program path in the record launchd and
    /// Background Task Management actually hold is readable only as root
    /// (`launchctl print system/…`) or through `sfltool dumpbtm`, so an
    /// unprivileged app cannot compare the registered record against its own
    /// bundle — which is precisely the comparison issue #79 wants. What it *can*
    /// establish is whether this bundle can supply the program its own job
    /// names, and that is all this answers.
    public static func programURL(forAppAt bundleURL: URL) -> URL? {
        let jobURL = bundleURL.appending(path: "Contents/Library/LaunchDaemons/\(plistName)")
        guard let data = try? Data(contentsOf: jobURL),
            let job = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
            let program = job["BundleProgram"] as? String,
            !program.isEmpty
        else { return nil }
        return bundleURL.appending(path: program)
    }

    /// Whether the program this bundle's launchd job names is on disk here and
    /// executable.
    ///
    /// A `false` is one honest explanation for a background item that never
    /// answers — an incomplete copy of Retreat has nothing to start. A `true`
    /// rules that explanation out and nothing more; see ``programURL(forAppAt:)``
    /// for what stays unknowable from here.
    public static func programIsPresent(forAppAt bundleURL: URL) -> Bool {
        guard let programURL = programURL(forAppAt: bundleURL) else { return false }
        // A directory carries the execute bit too, and launchd execs a file, so
        // both halves of the question are asked.
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: programURL.path,
            isDirectory: &isDirectory
        )
        return exists && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: programURL.path)
    }

    /// Registers the daemon. The user must then approve it in System Settings;
    /// ``state`` reports ``State/awaitingApproval`` until they do.
    public static func register() throws {
        try service.register()
    }

    /// Re-registers the daemon in one motion — unregister, then register — so
    /// launchd rebuilds the Background Task Management record and bootstraps
    /// the daemon it names (issue #93).
    ///
    /// A plain uninstall → reinstall can leave that record *approved* while
    /// the daemon is never bootstrapped: `SMAppService` reports `enabled`, the
    /// program is on disk, and launchd starts nothing (issue #93's log
    /// timeline). Toggling the background item off and on in System Settings
    /// cleared it, and this call is the app-side equivalent of that toggle.
    /// `register()` alone is not: nothing documents it re-bootstrapping a
    /// registration that already reads `enabled` — `enabled` is exactly the
    /// answer that hid issue #79 — so the unregister half is what makes the
    /// system let go of the stalled record before the register half rebuilds
    /// it.
    ///
    /// The unregister's own failure is deliberately swallowed: the register
    /// that follows is the half that matters, and it throws for itself. A
    /// throw from here means the attempt is not known to have changed
    /// anything, and the caller falls back to naming the state honestly
    /// (`BackgroundItemStartupEvidence` in the app target). If the unregister
    /// lands and the register does not, ``state`` reads ``State/notRegistered``
    /// — a state onboarding's approval source already re-registers from on its
    /// next request, so nothing is left quietly removed.
    ///
    /// **Who may call this.** Only the two failure paths that gate it on the
    /// daemon being unreachable — `warrantsRebootstrap(after:)` on the app's
    /// startup evidence carries the reasoning, which is the same reasoning
    /// that keeps bare unregistration out of this module (below).
    public static func rebootstrap() throws {
        try? service.unregister()
        try service.register()
    }

    // Deliberately absent: bare unregistration. Removing enforcement
    // components is the supported uninstaller's job, and it must refuse while
    // a Commitment is active (story 61) — so that call belongs behind that
    // refusal, not in the module every presentation process links.
    // ``rebootstrap()`` is not that call: it exists to bring a daemon *up*,
    // re-registers in the same motion, and its callers gate it on the daemon
    // being unreachable (issue #93).
    //
    // Ticket 0016 put it in the app target, in `SMAppServiceDaemonUnregistration`,
    // reachable only through `UninstallCoordinator`, which asks
    // ``UninstallGate`` on both sides of its confirmation. The privileged half
    // of the same uninstall asks again as root — see `docs/distribution.md`.
}
