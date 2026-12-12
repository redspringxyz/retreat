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
nonisolated enum PrivilegedComponentApproval: Hashable, Sendable {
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
nonisolated enum PrivilegedComponentObstacle: Hashable, Sendable {
    /// macOS did not allow it — the Allow button was not pressed inside the
    /// window macOS gives it, or a device-management profile is restricting
    /// extensions. Never presented as something Retreat can retry its way out
    /// of: only a trip to System Settings clears it.
    case notAllowed

    /// The app is not in `/Applications`, so macOS will not install a system
    /// extension from it. An ordinary first-run state for a direct download
    /// (ADR 0008), not something that has gone wrong.
    ///
    /// Reported only when this copy of Retreat genuinely is somewhere else. The
    /// numbered fix is "quit Retreat and move it", which is unfollowable from
    /// `/Applications` — so every path to this case cross-checks the app's
    /// location first (issue #55).
    case appNotInApplications

    /// macOS reported that it could not find the system extension to activate,
    /// on a copy of Retreat that carries it. Retreat names the code and stops
    /// there rather than attributing a cause it cannot see.
    case extensionNotFound(code: Int)

    /// macOS reported that it has no record of Retreat's background item, on a
    /// copy of Retreat that embeds the launchd property list the registration
    /// names. Again: named, not explained.
    case registrationNotFound

    /// macOS accepted the extension and will finish installing it after a
    /// restart. Its own case rather than an approval, because until the restart
    /// happens there is nothing on the network path and the end-to-end test
    /// would have nothing to prove.
    case restartRequired
    case invalidSignature(code: Int)
    case differentBuild
    case timedOut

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
        case .blocked(.differentBuild):
            self = .needsRecovery(.differentBuild)
        case .blocked(.invalidSignature(let code)):
            self = .needsRecovery(.invalidSignature(code: code))
        case .blocked(.timedOut):
            self = .needsRecovery(.timedOut)
        case .blocked(.approvalRefused):
            self = .needsRecovery(.notAllowed)
        case .blocked(.appNotInApplications):
            self = .needsRecovery(.appNotInApplications)
        case .blocked(.extensionNotFound(let code)):
            self = .needsRecovery(.extensionNotFound(code: code))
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
    ///
    /// `notFound` is where this used to lie. `SMAppService` reports it for an
    /// app outside `/Applications` *and* for a Mac whose Background Task
    /// Management holds no usable record of the daemon, and Retreat told both of
    /// them to move the app. So the location decides which of the two is said,
    /// and a Retreat already in `/Applications` gets the honest answer instead.
    init(
        backgroundItem state: DaemonRegistration.State,
        bundleAt bundleURL: URL = Bundle.main.bundleURL
    ) {
        switch state {
        case .enabled: self = .approved
        case .awaitingApproval: self = .waiting
        case .notRegistered: self = .notRequested
        case .notFound:
            self =
                AppBundleLocation.isUnderApplications(bundleURL)
                ? .needsRecovery(.registrationNotFound)
                : .needsRecovery(.appNotInApplications)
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
    func inspect() async
    var installedBuilds: [String] { get }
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
extension SystemExtensionApproving {
    func inspect() async {}
    var installedBuilds: [String] { [] }
}

@MainActor
final class SystemExtensionApprovalSource: SystemExtensionApproving {
    private let activator: SystemExtensionActivator

    init(activator: SystemExtensionActivator) {
        self.activator = activator
    }

    func inspect() async { await activator.inspect() }
    var installedBuilds: [String] { activator.installedBuilds }

    var approval: PrivilegedComponentApproval {
        PrivilegedComponentApproval(systemExtension: activator.state)
    }

    func observeApproval(_ observer: @escaping @Sendable (PrivilegedComponentApproval) -> Void) {
        activator.observe { state in observer(PrivilegedComponentApproval(systemExtension: state)) }
    }

    func requestApproval() {
        Task {
            await activator.inspect()
            // Never submit based on an inconclusive inspection. The
            // installation can change while someone is in System Settings.
            switch activator.state {
            case .notRequested, .blocked(.differentBuild), .blocked(.approvalRefused):
                activator.activateIfSupported()
            default:
                break
            }
        }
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
///
/// The mechanism is injected rather than called statically so that the rules
/// about *when* Retreat asks — the part that dead-ended a real install — can be
/// tested without a Mac that will register a root daemon.
@MainActor
final class BackgroundItemApprovalSource: BackgroundItemApproving {
    private let bundleURL: URL
    private let readState: @MainActor () -> DaemonRegistration.State
    private let register: @MainActor () throws -> Void

    private var registrationObstacle: PrivilegedComponentObstacle?

    nonisolated init(
        bundleURL: URL = Bundle.main.bundleURL,
        readState: @escaping @MainActor () -> DaemonRegistration.State = {
            DaemonRegistration.state
        },
        register: @escaping @MainActor () throws -> Void = { try DaemonRegistration.register() }
    ) {
        self.bundleURL = bundleURL
        self.readState = readState
        self.register = register
    }

    var approval: PrivilegedComponentApproval {
        let detected = PrivilegedComponentApproval(backgroundItem: readState(), bundleAt: bundleURL)
        guard let registrationObstacle else { return detected }

        // What `register()` threw is more specific evidence about the same
        // question than the status that follows it, so it wins — but only over
        // the two states it can explain. It must never overwrite "this app is
        // not in /Applications", which is a location fact rather than a guess.
        switch detected {
        case .notRequested, .needsRecovery(.registrationNotFound):
            return .needsRecovery(registrationObstacle)
        case .approved, .waiting, .needsRecovery:
            return detected
        }
    }

    /// Asks macOS to register the daemon, when its state is one that asking
    /// could move.
    ///
    /// `notFound` is included, and that is the fix. A Mac whose Background Task
    /// Management holds no record of the daemon — or a stale one from an earlier
    /// install — reports `notFound`, and the old guard turned that into the one
    /// state in which Retreat would never even try: registration is the only
    /// call that could create the record, or return a real reason it cannot
    /// (issue #55).
    func requestApproval() {
        guard AppBundleLocation.isUnderApplications(bundleURL) else { return }
        switch readState() {
        case .enabled, .awaitingApproval:
            return
        case .notRegistered, .notFound:
            break
        }

        do {
            try register()
            registrationObstacle = nil
        } catch {
            registrationObstacle = .unattributed(code: (error as NSError).code)
        }
    }
}
