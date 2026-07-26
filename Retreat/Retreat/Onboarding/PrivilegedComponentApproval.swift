import Foundation
import Observation
import RetreatIPC
import SystemExtensions

/// The two things macOS must let Retreat run before it can make Websites
/// unavailable system-wide (ADR 0008: direct distribution means the user
/// approves both by hand).
///
/// Two rows, because there are two approvals and they can be in different
/// states: an approved extension and an unapproved background item is an
/// ordinary halfway house, and a single "permissions" row would have to lie
/// about one of them.
enum PrivilegedComponent: String, Hashable, Sendable, CaseIterable, Identifiable {
    /// The RetreatFilter network extension — what actually sees and drops
    /// flows (ticket 0005).
    case systemExtension

    /// The root launch daemon that holds Commitment state independently of any
    /// user interface (ticket 0003, ADR 0013). Registered with `SMAppService`
    /// and approved under Login Items.
    case backgroundItem

    var id: Self { self }
}

/// How far one privileged component has got, in terms onboarding can render.
///
/// Deliberately not a `Bool`. "Waiting for a human in System Settings" is the
/// state onboarding exists to guide someone through, and it is neither approved
/// nor a problem to recover from.
enum PrivilegedComponentApproval: Hashable, Sendable {
    /// Retreat has not asked yet.
    case notRequested

    /// Asked for, and macOS is waiting for a person. Nothing Retreat can do
    /// moves this on — which is exactly why the row keeps watching rather than
    /// offering an "I did it" button.
    case waiting

    /// macOS has granted it.
    case approved

    /// Something is standing in the way that a person has to clear.
    case needsRecovery(PrivilegedComponentObstacle)

    var isApproved: Bool { self == .approved }

    /// Whether the row is live-watching for a change it cannot cause.
    var isWatching: Bool { self == .waiting }

    var obstacle: PrivilegedComponentObstacle? {
        guard case .needsRecovery(let obstacle) = self else { return nil }
        return obstacle
    }
}

/// What is standing between Retreat and an approved component, named well
/// enough to tell someone how to clear it (App Map decision #4: "names the
/// likely cause and how to fix it").
enum PrivilegedComponentObstacle: Hashable, Sendable {
    /// macOS did not allow it — the Allow button was not pressed inside the
    /// window macOS gives it, or a device-management profile is restricting
    /// extensions. Never presented as something Retreat can retry its way out
    /// of: only a trip to System Settings clears it.
    case notAllowed

    /// The app is not in `/Applications`, so macOS will not install a system
    /// extension from it. An ordinary first-run state for a direct download
    /// (ADR 0008), not an error.
    case appNotInApplications

    /// macOS accepted the extension and will finish installing it after a
    /// restart. Its own case rather than an approval, because until the restart
    /// happens there is nothing on the network path and the end-to-end test
    /// would have nothing to prove.
    case restartRequired

    /// Something Retreat cannot attribute, kept with its code so a diagnostic
    /// can be specific without this enum enumerating every failure macOS has.
    case unattributed(code: Int)
}

// MARK: - Mapping from the mechanisms

extension PrivilegedComponentApproval {
    /// Ticket 0005's activation state, as a checklist row.
    ///
    /// ``SystemExtensionActivationBlocker/superseded`` maps to ``waiting``
    /// rather than to a recovery panel: it means a second request replaced the
    /// first, which is ordinary when activation is asked for twice and is not
    /// something to put in front of a person.
    nonisolated init(systemExtension state: SystemExtensionActivationState) {
        switch state {
        case .notRequested:
            self = .notRequested
        case .requesting, .awaitingApproval:
            self = .waiting
        case .installed:
            self = .approved
        case .installsAfterRestart:
            self = .needsRecovery(.restartRequired)
        case .blocked(.superseded):
            self = .waiting
        case .blocked(.approvalRefused):
            self = .needsRecovery(.notAllowed)
        case .blocked(.appNotInApplications):
            self = .needsRecovery(.appNotInApplications)
        case .blocked(.other(let code)):
            self = .needsRecovery(.unattributed(code: code))
        }
    }

    /// Ticket 0003's `SMAppService` registration state, as a checklist row.
    ///
    /// `requiresApproval` covers both "registered a moment ago" and "the user
    /// turned it off in System Settings afterwards" — macOS does not
    /// distinguish them, so neither does Retreat. Both are a person's decision
    /// to make and both keep the row watching.
    init(backgroundItem state: DaemonRegistration.State) {
        switch state {
        case .enabled: self = .approved
        case .awaitingApproval: self = .waiting
        case .notRegistered: self = .notRequested
        case .notFound: self = .needsRecovery(.appNotInApplications)
        }
    }
}

/// Both components' approvals, together.
///
/// A small type rather than a bare dictionary so the questions onboarding asks
/// of the pair — are they all approved, has anything been asked for yet — have
/// one answer each, and a new component cannot be added without them being
/// re-read.
struct PrivilegedComponentApprovals: Hashable, Sendable {
    private var storage: [PrivilegedComponent: PrivilegedComponentApproval]

    init(_ storage: [PrivilegedComponent: PrivilegedComponentApproval] = [:]) {
        self.storage = storage
    }

    /// Every component, in a fixed order, whether or not it has been asked for.
    /// An unasked component is ``PrivilegedComponentApproval/notRequested`` —
    /// there is no way to render a partial checklist that hides a row.
    subscript(component: PrivilegedComponent) -> PrivilegedComponentApproval {
        get { storage[component] ?? .notRequested }
        set { storage[component] = newValue }
    }

    var all: [(component: PrivilegedComponent, approval: PrivilegedComponentApproval)] {
        PrivilegedComponent.allCases.map { ($0, self[$0]) }
    }

    var allAreApproved: Bool {
        PrivilegedComponent.allCases.allSatisfy { self[$0].isApproved }
    }

    /// Whether anything has been asked for yet — the difference between a fresh
    /// Mac (which starts at the welcome) and one partway through the hand-off.
    var hasBeenAskedFor: Bool {
        PrivilegedComponent.allCases.contains { self[$0] != .notRequested }
    }

    /// The first component with something a person has to clear, and what it is.
    ///
    /// One panel at a time, in checklist order: two recovery panels stacked
    /// would ask someone to hold two unrelated fixes in mind, and clearing the
    /// first often clears the second.
    var firstNeedingRecovery: (component: PrivilegedComponent, obstacle: PrivilegedComponentObstacle)? {
        for component in PrivilegedComponent.allCases {
            if let obstacle = self[component].obstacle { return (component, obstacle) }
        }
        return nil
    }
}

// MARK: - Seams onto the mechanisms

/// The system extension half of step 2 (ticket 0005's activator, behind a seam).
///
/// A seam because the real one cannot run in a test — installing a system
/// extension needs a Developer ID signature, a provisioning profile carrying
/// the Network Extension capability, the app in `/Applications` and a human at
/// System Settings — while every rule onboarding keeps about it can and must be.
@MainActor
protocol SystemExtensionApproving: AnyObject {
    var approval: PrivilegedComponentApproval { get }

    /// Live detection: called immediately with the current approval, then on
    /// every change, from whatever thread macOS answers on.
    func observeApproval(_ observer: @escaping @Sendable (PrivilegedComponentApproval) -> Void)

    /// Submits the activation request. Safe to call more than once — macOS
    /// treats a request for an already-active extension of the same version as
    /// a no-op (ADR 0014 keeps it installed and authorized at all times).
    func requestApproval()
}

/// The background item half of step 2 (ticket 0003's `SMAppService`
/// registration, behind a seam).
///
/// No callback API exists for `SMAppService.status`, so onboarding polls it.
/// That is still *live detection* in the sense decision #4 means: the row flips
/// on macOS granting the approval, not on the user telling Retreat they did it.
@MainActor
protocol BackgroundItemApproving: AnyObject {
    var approval: PrivilegedComponentApproval { get }

    /// Registers the daemon, if it is not registered already.
    func requestApproval()
}

/// The real system-extension source: ticket 0005's activator.
@MainActor
final class SystemExtensionApprovalSource: SystemExtensionApproving {
    private let activator: SystemExtensionActivator

    /// `nonisolated` so it can be a default argument, which is evaluated in the
    /// caller's context and need not be the main actor.
    nonisolated init(activator: SystemExtensionActivator = SystemExtensionActivator()) {
        self.activator = activator
    }

    var approval: PrivilegedComponentApproval {
        PrivilegedComponentApproval(systemExtension: activator.state)
    }

    func observeApproval(_ observer: @escaping @Sendable (PrivilegedComponentApproval) -> Void) {
        activator.observe { state in observer(PrivilegedComponentApproval(systemExtension: state)) }
    }

    func requestApproval() {
        activator.activateIfSupported()
    }
}

/// A system-extension source that reports what it is told to and asks macOS for
/// nothing — what previews and tests get.
///
/// It defaults to ``PrivilegedComponentApproval/notRequested`` rather than to an
/// approval: a stub that started out approved would let a surface be built
/// against a permission nobody has granted.
@MainActor
@Observable
final class StubSystemExtensionApproval: SystemExtensionApproving {
    var approval: PrivilegedComponentApproval {
        didSet { for observer in observers { observer(approval) } }
    }

    /// How many times an activation was asked for, so a test can assert that
    /// the step asks once rather than on every redraw.
    private(set) var requests = 0

    private var observers: [@Sendable (PrivilegedComponentApproval) -> Void] = []

    init(approval: PrivilegedComponentApproval = .notRequested) {
        self.approval = approval
    }

    func observeApproval(_ observer: @escaping @Sendable (PrivilegedComponentApproval) -> Void) {
        observers.append(observer)
        observer(approval)
    }

    func requestApproval() {
        requests += 1
    }
}

/// A background-item source that reports what it is told to and registers
/// nothing.
@MainActor
@Observable
final class StubBackgroundItemApproval: BackgroundItemApproving {
    var approval: PrivilegedComponentApproval

    private(set) var requests = 0

    init(approval: PrivilegedComponentApproval = .notRequested) {
        self.approval = approval
    }

    func requestApproval() {
        requests += 1
    }
}

/// The real background-item source: `SMAppService` daemon registration.
///
/// A refused `register()` is remembered, because `SMAppService.status` reports
/// `notRegistered` afterwards — indistinguishable from never having asked — and
/// a row that said "not asked for yet" after Retreat asked and was refused
/// would be Retreat mis-stating its own history.
@MainActor
final class BackgroundItemApprovalSource: BackgroundItemApproving {
    private var registrationObstacle: PrivilegedComponentObstacle?

    nonisolated init() {}

    var approval: PrivilegedComponentApproval {
        let detected = PrivilegedComponentApproval(backgroundItem: DaemonRegistration.state)
        if case .notRequested = detected, let registrationObstacle {
            return .needsRecovery(registrationObstacle)
        }
        return detected
    }

    func requestApproval() {
        guard DaemonRegistration.state == .notRegistered else { return }
        do {
            try DaemonRegistration.register()
            registrationObstacle = nil
        } catch {
            registrationObstacle = .unattributed(code: (error as NSError).code)
        }
    }
}
