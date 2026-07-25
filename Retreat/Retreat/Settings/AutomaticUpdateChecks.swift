import Foundation

/// The updater's preference seam — **ticket 0015 (issue #31) owns everything
/// behind it.**
///
/// This ticket wires the toggle and nothing else. Discovery, download, staging
/// and the deferred install belong to 0015, and the one rule they have to keep
/// is already an ADR rather than a detail of this protocol: an update may be
/// found and staged during an active Commitment, but no component may be
/// replaced until it ends (ADR 0016, stories 86–87).
///
/// The protocol says only whether Retreat should look. It deliberately has no
/// way to ask for an install, so nothing on the Settings surface can become a
/// path to replacing the daemon while a Commitment is running.
@MainActor
protocol AutomaticUpdateChecking {
    func setChecksAutomatically(_ enabled: Bool)
}

/// The stand-in until ticket 0015 lands: it accepts the preference, which is
/// already stored, and looks for nothing.
///
/// Named for what it is rather than for what it does not do — deferral is the
/// product rule (ADR 0016), and this is the object that rule will hang from.
@MainActor
struct DeferredUpdateChecks: AutomaticUpdateChecking {
    /// `nonisolated` so it can be a default argument: this type is
    /// `@MainActor`, and a default argument is evaluated in the caller's
    /// context, which need not be.
    nonisolated init() {}

    func setChecksAutomatically(_ enabled: Bool) {}
}
