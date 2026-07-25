import Foundation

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
