import Foundation
import Observation

/// Where a menu bar entry lands once the window is up.
enum MenuBarDestination: Hashable, Sendable {
    /// The window as it stands — the collection, the status card, or the setup
    /// gate, whichever the state calls for.
    case mainWindow

    /// The four onboarding steps: Welcome → Install & authorize → End-to-end
    /// test → Done (ui-spec §6, ticket 0012).
    case onboarding

    /// The four beats: What → How long → Preview → Confirm (ui-spec §8).
    case activationFlow

    /// The three strengthening verbs (ADR 0004).
    case strengthen

    case settings
}

/// The rule that makes ADR 0006 structural on the menu bar side.
///
/// ``MenuBarPresentation`` already declines to *offer* a start while a
/// Commitment is running. This is the second layer: whatever asks, the routing
/// re-reads the status and sends every start to strengthening. Two independent
/// checks, because a menu built a moment before a Commitment began would
/// otherwise be holding a live start entry (story 30).
///
/// Note what is missing: there is no destination that stops, shortens or
/// suspends anything, so no menu bar entry can be routed to one.
enum MenuBarRouting {
    static func destination(
        of intent: MenuBarIntent,
        in status: EnforcementStatus
    ) -> MenuBarDestination {
        switch intent {
        case .finishSetup:
            // Re-read, like every other entry here: setup finished between the
            // menu being drawn and the click lands on the window it is now
            // showing, rather than on four steps with nothing left to do.
            return status == .setupIncomplete ? .onboarding : .mainWindow
        case .openRetreat:
            return .mainWindow
        case .openSettings:
            return .settings
        case .viewStatusAndStrengthen:
            return status.activeCommitment == nil ? .mainWindow : .strengthen
        case .startCommitment:
            if status.activeCommitment != nil { return .strengthen }
            // Not merely "not active": the flow is entered only from a state
            // that can actually reach a Commitment, so a start never opens four
            // beats that end in a refusal (ADR 0014).
            return status.canStartCommitment ? .activationFlow : .mainWindow
        }
    }
}

/// The menu bar's request, waiting for the window to pick it up.
///
/// A tiny object rather than a callback, because the two surfaces are in the
/// same process but not in the same view tree: the menu bar can be clicked with
/// no window on screen at all, so what it produces has to survive until one
/// exists (ui-spec §12).
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
@Observable
final class MenuBarRouter {
    /// The entry waiting to be acted on, or `nil` when there is none.
    ///
    /// At most one: a person who clicks twice before the window appears means
    /// the second thing, not both.
    private(set) var pending: MenuBarIntent?

    func request(_ intent: MenuBarIntent) {
        pending = intent
    }

    /// Takes the request, if there is one, and clears it — so reopening a
    /// window later does not replay something the user asked for once.
    func consume() -> MenuBarIntent? {
        defer { pending = nil }
        return pending
    }
}
