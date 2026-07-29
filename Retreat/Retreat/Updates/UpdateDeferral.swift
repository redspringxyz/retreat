import Foundation
import RetreatCore
import RetreatIPC

/// An update the updater has discovered, downloaded and written to disk,
/// waiting for permission to replace what is running (ADR 0016, stories 86–87).
///
/// Staging is deliberately unconditional. ADR 0016 defers *replacement*, not
/// discovery or download — an update that could not even be fetched during a
/// Commitment would only become an update installed in a hurry the moment one
/// ended, on a Mac that had spent the Commitment out of date.
struct StagedUpdate: Hashable, Sendable {
    /// The version as a person reads it — `"1.2"`, not a build number. What
    /// the dialog names.
    let version: String

    /// Where the release notes are, when the appcast names them. Optional
    /// because a feed need not carry them, and a "Release notes" button that
    /// opened nothing would be worse than no button.
    let releaseNotesURL: URL?

    init(version: String, releaseNotesURL: URL? = nil) {
        self.version = version
        self.releaseNotesURL = releaseNotesURL
    }
}

/// How a staged update reached the gate — which decides who has already been
/// asked, and therefore who still must be.
///
/// The distinction exists because Sparkle has two ways of arriving with an
/// update. Its silent path downloads in the background and would install at
/// quit with nobody ever asked; its interactive path is a person clicking
/// through Sparkle's own UI, which asks before it relaunches. The gate's
/// ruling is the same either way — what differs is whether a permitted
/// install may proceed without a confirmation, and only the origin can say.
enum UpdateOfferOrigin: Hashable, Sendable {
    /// The updater downloaded and staged the update on its own. Nobody has
    /// been asked anything, so whatever the gate rules, no replacement may
    /// follow without a person confirming it first.
    case stagedSilently

    /// A person already chose to install in the updater's own flow. A
    /// permitted install may proceed without Retreat asking the same question
    /// twice.
    case userAccepted
}

/// Whether a staged update may replace app, daemon or system-extension
/// components right now.
enum UpdateInstallationRuling: Hashable, Sendable {
    /// No Commitment is running. The updater proceeds under its own flow,
    /// which asks before it relaunches.
    case mayInstall

    /// Something is running, or Retreat cannot see whether something is. The
    /// update stays on disk and stays staged.
    case deferred(UpdateDeferralCause)
}

/// Why an installation is waiting — and, when Retreat knows, until when.
enum UpdateDeferralCause: Hashable, Sendable {
    /// A Commitment is running. The End Time travels with the cause so the
    /// dialog can say when the wait ends without going back to the daemon for
    /// it.
    case commitmentActive(endsAt: ProjectedEndTime)

    /// The daemon did not answer, so Retreat does not know whether a
    /// Commitment is running. Deferring is the only honest reading: the
    /// alternative is replacing the components that enforce a Commitment which
    /// may well exist.
    case enforcementStateUnknown
}

/// ADR 0016, as one pure function.
///
/// **This is the whole rule, and it is deliberately somewhere a replacement
/// cannot avoid.** ``UpdateController`` asks it immediately before the only
/// call in Retreat that can replace a component, with a status fetched for the
/// occasion rather than one a surface happened to be holding.
///
/// Pure, and therefore askable twice: the controller asks once before it puts
/// the confirmation on screen and again after it comes back, because a modal
/// stays open for as long as a person takes to read it and a Commitment can
/// start in that time.
enum UpdateInstallationGate {
    /// - Parameter status: the daemon's answer, or `nil` when it did not give
    ///   one. `nil` is not "no Commitment"; it is "no answer", and it defers.
    static func ruling(for status: DaemonStatus?) -> UpdateInstallationRuling {
        guard let status else { return .deferred(.enforcementStateUnknown) }

        switch status.commitment {
        case .active(let active):
            // Health does not enter into it. A Degraded Commitment is still a
            // Commitment being retried until its End Time (ADR 0018), and
            // swapping the components out from under those retries is the one
            // thing ADR 0016 forbids.
            return .deferred(.commitmentActive(endsAt: active.projectedEndTime))

        case .idle, .expired:
            // Enforcement health is not asked about here either, and for the
            // opposite reason: with no Commitment there is nothing an
            // installation could open a gap in, and refusing would strand a Mac
            // that cannot verify enforcement on the version that cannot verify
            // it.
            return .mayInstall
        }
    }
}
