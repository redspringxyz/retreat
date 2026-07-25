import Foundation

/// The updater, as far as Retreat is concerned.
///
/// **It has no install verb.** The only way anything gets replaced is that the
/// updater itself, having downloaded and staged an update, asks its
/// ``installationDecider`` whether it may proceed, and is handed back a
/// permission or a refusal. Retreat can therefore *withhold* an installation
/// and can never *cause* one out of turn — which is ADR 0016's rule expressed
/// as a shape rather than as a check somebody has to remember to write. It is
/// the same device ``AutomaticUpdateChecking`` uses one layer up, so that
/// neither Settings nor the updater seam is a path to replacing the daemon
/// mid-Commitment.
///
/// **Sparkle 2 is the intended implementation** (ADR 0008: direct distribution
/// means Retreat owns its update path, and Sparkle is the standard for it), and
/// this protocol is shaped to its API:
///
/// - ``setChecksAutomatically(_:)`` is `SPUUpdater.automaticallyChecksForUpdates`.
/// - ``installationDecider`` is answered from
///   `SPUUpdaterDelegate.updater(_:shouldPostponeRelaunchForUpdate:untilInvoking:)`
///   — the delegate hook that hands over the invocation which performs the
///   replacement, and which a host may hold indefinitely. That invocation is
///   the closure ``UpdateInstallationDeciding/mayInstall(_:resuming:)`` retains.
///
/// Sparkle is *not linked yet*: it needs a Developer ID-signed build, an
/// EdDSA-signed appcast and somewhere to host it, none of which exist until
/// ticket 0016 (issue #32). Linking it now would add a binary dependency no
/// test could exercise and a feed no build could verify. See
/// `docs/design/updates.md` for the adoption checklist; until it is done the
/// shipping app is wired to ``NoUpdater``.
@MainActor
protocol UpdateDriving: AnyObject, AutomaticUpdateChecking {
    /// Who is asked before anything is replaced. Held weakly by
    /// implementations: the controller owns the updater, not the other way
    /// round.
    var installationDecider: (any UpdateInstallationDeciding)? { get set }
}

/// The question an updater must ask before it replaces anything.
@MainActor
protocol UpdateInstallationDeciding: AnyObject {
    /// - Parameters:
    ///   - update: what is on disk and ready.
    ///   - install: the updater's own resume — invoking it replaces components
    ///     and relaunches. Retained only while a deferral lasts, and invoked
    ///     only on the line after a fresh ``UpdateInstallationGate`` ruling.
    /// - Returns: whether the updater may proceed now.
    func mayInstall(
        _ update: StagedUpdate,
        resuming install: @escaping @MainActor () -> Void
    ) async -> UpdateInstallationRuling
}

/// How the updater is configured, as values rather than as calls buried in a
/// delegate — so the two ADRs that constrain it can be checked by a test rather
/// than by reading code (see ``UpdaterConfigurationTests``).
///
/// Every field maps to one Sparkle property; ticket 0016 applies them when it
/// links the framework.
struct UpdaterConfiguration: Hashable, Sendable {
    /// `SPUUpdater.feedURL`. The whole of the network use ADR 0017 permits the
    /// updater, and it must identify nothing about this Mac.
    let feedURL: URL

    /// Whether ``feedURL`` is still the stand-in ticket 0016 replaces. Stated
    /// so a placeholder cannot quietly become the shipping answer.
    let feedIsPlaceholder: Bool

    /// `SPUUpdater.sendsSystemProfile`. **False, and not a preference.**
    /// Sparkle's profile carries OS version, model, language, CPU and
    /// app-usage counters — a per-Mac usage ping however it is labelled, and
    /// ADR 0011 rules those out. Retreat's update check asks for a feed and
    /// says nothing about itself beyond the version in its User-Agent.
    let sendsSystemProfile: Bool

    /// `SPUUpdater.automaticallyDownloadsUpdates`. True: ADR 0016 wants an
    /// update *staged* during a Commitment, so that expiry is followed by an
    /// install rather than by a download.
    let automaticallyDownloadsUpdates: Bool

    /// Sparkle's "install on quit" behaviour. **False.** It would replace
    /// components without asking anyone, which is both the mid-Commitment
    /// replacement the gate exists to prevent and the mid-session surprise the
    /// ticket rules out.
    let automaticallyInstallsUpdates: Bool

    /// `SPUUpdater.updateCheckInterval`. Daily: often enough that a 24-hour
    /// Commitment does not hold an update for long, rare enough that the feed
    /// request is not a heartbeat.
    let checkInterval: TimeInterval

    /// The configuration Retreat ships.
    static let retreat = UpdaterConfiguration(
        feedURL: placeholderFeedURL,
        feedIsPlaceholder: true,
        sendsSystemProfile: false,
        automaticallyDownloadsUpdates: true,
        automaticallyInstallsUpdates: false,
        checkInterval: 24 * 60 * 60
    )

    /// Where the appcast will live, pending ticket 0016 (issue #32), which owns
    /// hosting it and the EdDSA key that signs it. A path with no query, so the
    /// request carries nothing but "which feed".
    static let placeholderFeedURL = URL(
        string: "https://redspringxyz.github.io/retreat/appcast.xml")!
}

/// The updater in a process that has none.
///
/// Three of them: the test host, SwiftUI previews, and — until ticket 0016
/// links Sparkle — the shipping app. It accepts the preference, remembers it,
/// and looks for nothing, which is the honest behaviour for a build that could
/// not verify a downloaded update anyway (ADR 0008 wants a signed, notarized
/// update path; an unsigned development build has none).
///
/// Everything *around* it is real: the gate, the dialogs, the post-expiry
/// prompt and their tests all run against this seam, so adopting Sparkle is a
/// change of one composition line rather than of the rule.
@MainActor
final class NoUpdater: UpdateDriving {
    var installationDecider: (any UpdateInstallationDeciding)?

    private(set) var checksAutomatically = false

    /// `nonisolated` so it can be a default argument: this type is
    /// `@MainActor`, and a default argument is evaluated in the caller's
    /// context, which need not be.
    nonisolated init() {}

    func setChecksAutomatically(_ enabled: Bool) {
        checksAutomatically = enabled
    }
}
