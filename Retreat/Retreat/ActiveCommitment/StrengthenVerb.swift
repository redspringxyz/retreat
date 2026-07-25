import Foundation
import RetreatCore
import RetreatIPC

/// Everything a running Commitment can be asked to do.
///
/// The list is closed on purpose, and it is the *only* list the active surfaces
/// build their controls from. That makes ADR 0004's rule structural rather than
/// a habit: a view cannot offer a fourth verb without adding a case here, and a
/// case that stopped, paused, shortened or shrank a Commitment would fail
/// ``ActiveCommitmentSurfaceTests`` and would have nothing to call — the
/// daemon's wire surface (``DaemonOperation``) has no such operation either.
///
/// There is deliberately no `isEnabled` anywhere near this type. A disabled
/// stop control is still a stop control on screen; ui-spec §9 says these do not
/// exist, not that they are unavailable.
enum StrengthenVerb: String, CaseIterable, Identifiable, Hashable, Sendable {
    /// Add Websites — new or already in the collection — straight to the active
    /// Scope (story 35).
    case addWebsites

    /// Add Groups, resolved to concrete Websites at the moment of strengthening
    /// (stories 36–37).
    case addGroups

    /// Move the End Time later, within the original 24-hour boundary
    /// (stories 38–40).
    case extend

    var id: Self { self }

    var title: String {
        switch self {
        case .addWebsites: ActiveCommitmentCopy.addWebsitesTitle
        case .addGroups: ActiveCommitmentCopy.addGroupsTitle
        case .extend: ActiveCommitmentCopy.extendTitle
        }
    }

    var subtitle: String {
        switch self {
        case .addWebsites: ActiveCommitmentCopy.addWebsitesSubtitle
        case .addGroups: ActiveCommitmentCopy.addGroupsSubtitle
        case .extend: ActiveCommitmentCopy.extendSubtitle
        }
    }

    var systemImage: String {
        switch self {
        case .addWebsites: "plus.circle"
        case .addGroups: "folder.badge.plus"
        case .extend: "clock.badge.checkmark"
        }
    }

    /// The daemon operation this verb reaches. Every case maps onto one that
    /// only ever makes a Commitment stricter.
    var operation: DaemonOperation {
        switch self {
        case .addWebsites, .addGroups: .strengthen
        case .extend: .extend
        }
    }
}

/// How much End Time an extension adds.
///
/// Every option is strictly positive, and there is no way to express a negative
/// one: the type has no case, no sign and no zero that could shorten a
/// Commitment (ADR 0004, story 32). Options past the original 24-hour boundary
/// are not offered — and the daemon re-checks the boundary anyway, so the UI's
/// clamp is convenience, never the guarantee.
struct ExtensionOption: Hashable, Sendable, Identifiable {
    /// Always > 0.
    let minutes: Int

    var id: Int { minutes }

    var additionalSeconds: TimeInterval { TimeInterval(minutes) * 60 }

    var title: String { ActiveCommitmentCopy.extensionOptionTitle(minutes: minutes) }

    /// Returns `nil` for anything that would not move the End Time later.
    init?(minutes: Int) {
        guard minutes > 0 else { return nil }
        self.minutes = minutes
    }

    /// The amounts the extend dialog offers, before the boundary narrows them.
    static let offered: [ExtensionOption] = [15, 30, 60, 120, 240].compactMap(ExtensionOption.init)

    /// The offered amounts that still fit inside `maximumExtension` seconds.
    ///
    /// When less slack is left than the smallest preset, the remainder itself is
    /// offered — whole minutes only, so the proposal cannot round its way past
    /// the boundary. The last few minutes of a Commitment's permitted span stay
    /// reachable rather than quietly disappearing.
    ///
    /// Empty only when there is genuinely nothing left to add, which is the
    /// surface's cue to say *why* rather than to render an empty row
    /// (ui-spec §9).
    static func available(within maximumExtension: TimeInterval) -> [ExtensionOption] {
        let fitting = offered.filter { $0.additionalSeconds <= maximumExtension }
        guard fitting.isEmpty else { return fitting }
        let wholeMinutesLeft = Int((maximumExtension / 60).rounded(.down))
        return [ExtensionOption(minutes: wholeMinutesLeft)].compactMap { $0 }
    }
}
