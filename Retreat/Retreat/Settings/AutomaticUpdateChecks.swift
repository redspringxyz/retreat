import Foundation

/// The updater's preference seam: whether Retreat looks for updates on its
/// own, a way to ask it to look right now, and when it last did.
///
/// The protocol says only whether and when Retreat should *look*. It
/// deliberately has no way to ask for an install, so nothing on the Settings
/// surface can become a path to replacing the daemon while a Commitment is
/// running — the rule being an ADR rather than a detail of this protocol
/// (ADR 0016, stories 86–87): an update may be found and staged during an
/// active Commitment, but no component may be replaced until it ends.
///
/// ``UpdateController`` implements it in the shipping app, and keeps the same
/// shape one layer down: the updater seam it drives has no install verb either
/// (``UpdateDriving``). ``NoUpdater`` stands in wherever there is no updater at
/// all — previews, the test host, and the app itself until ticket 0016 links
/// Sparkle.
@MainActor
protocol AutomaticUpdateChecking {
    func setChecksAutomatically(_ enabled: Bool)

    /// Asks the updater to look now (Sparkle: `SPUUpdater.checkForUpdates()`).
    /// A check, never an install — what happens to anything found is the
    /// installation gate's question, same as an automatic check's.
    func checkNow()

    /// When the updater last completed a check (Sparkle:
    /// `SPUUpdater.lastUpdateCheckDate`), or `nil` when it never has.
    var lastCheckDate: Date? { get }
}
