import Foundation
import RetreatCore

/// A request to start a Commitment.
///
/// The app sends *what the user chose* plus a snapshot of the Website
/// collection; the daemon resolves the Scope itself and keeps only the result
/// (ADR 0005). The daemon never reads the app's collection store — not at
/// activation and not afterwards — so no later collection edit, and no
/// compromise of the app-side store, can reach an active Scope.
public struct ActivationRequest: Hashable, Sendable, Codable {
    /// The Groups, or the explicit All Websites choice, the user selected.
    public let selection: CommitmentSelection

    /// The Website collection as the app sees it at this instant, including
    /// Group membership. Used once, to resolve `selection`, then discarded.
    public let collectionSnapshot: [Website]

    /// The chosen duration. At most 24 hours (ADR 0004).
    public let duration: CommitmentDuration

    public init(
        selection: CommitmentSelection,
        collectionSnapshot: [Website],
        duration: CommitmentDuration
    ) {
        self.selection = selection
        self.collectionSnapshot = collectionSnapshot
        self.duration = duration
    }
}

/// A request to strengthen the active Commitment's Scope.
///
/// Both cases are strictly additive by construction — there is no case that
/// names domains to remove, because removal is not a capability the daemon has
/// (ADR 0004, stories 33–37).
public enum ScopeAddition: Hashable, Sendable, Codable {
    /// Add specific Websites to the active Scope (story 35).
    case websites(Set<Domain>)

    /// Add Groups, or All Websites, resolved against `collectionSnapshot` at
    /// the moment of strengthening (stories 36–37), so that later collection
    /// edits still cannot alter the active Scope.
    case selection(CommitmentSelection, collectionSnapshot: [Website])
}

/// A request to move the End Time later.
///
/// Expressed as a target End Time (`extend(to:)`). The daemon converts it into
/// remaining duration — the firm number — and validates it against the
/// original 24-hour activation boundary, never against the latest extension
/// (ADR 0004, stories 39–40).
public struct ExtensionRequest: Hashable, Sendable, Codable {
    public let newEndTime: ProjectedEndTime

    public init(newEndTime: ProjectedEndTime) {
        self.newEndTime = newEndTime
    }
}

/// Negotiate support through DaemonStatus before wrapping a mutation.
/// A reply lost after the durable write can then be reconciled by ID.
public struct CommandEnvelope<Payload: Codable & Sendable>: Codable, Sendable {
    public let commandID: UUID
    public let payload: Payload

    public init(commandID: UUID, payload: Payload) {
        self.commandID = commandID
        self.payload = payload
    }
}

/// Only an idle daemon can reserve a maintenance window. This never
/// authorizes any change to an existing Commitment.
public enum MaintenanceRequest: Codable, Hashable, Sendable {
    case reserve(UUID)
    case finish(UUID)
}
