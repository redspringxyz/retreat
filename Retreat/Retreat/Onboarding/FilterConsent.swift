import Foundation
import Observation
import RetreatIPC

/// Where macOS's filter-content consent stands — the "Would Like to Filter
/// Network Content" alert that guards the first `saveToPreferences`.
///
/// The third thing step 2 waits on, and the one that used to ambush people: the
/// daemon's first successful save happened inside the enforcement test, so the
/// alert arrived over a running check and the test failed with it still on
/// screen. Now the app asks the daemon to save as soon as the other two
/// approvals land, so the alert appears while the checklist — and its
/// choose-Allow note (issue #93) — is what is behind it.
///
/// Deliberately not a fourth ``PrivilegedComponent``: those are programs macOS
/// runs for Retreat, with recovery panels about installation. This is one
/// alert, observed indirectly — macOS offers no "was consent granted?" API, so
/// what Retreat can actually see is whether macOS holds the enabled filter
/// configuration the save produces (`readiness.filterConfigurationIsEnabled`).
enum FilterConsentState: Hashable, Sendable {
    /// Retreat has not asked the daemon to save the configuration yet — the
    /// approvals the save depends on are still in flight.
    case notYetAsked

    /// The daemon has been asked to save. On a Mac that has never consented,
    /// macOS's alert is on screen or about to be; on one that consented
    /// before, the save completes silently. Either way Retreat is watching,
    /// not asserting.
    case waiting

    /// macOS holds Retreat's filter configuration, enabled. The save
    /// completed, which is the strongest evidence of consent there is.
    case granted

    var isGranted: Bool { self == .granted }
}

/// Onboarding's seam onto the consent hand-off, shaped like the other two
/// approval seams: the surface reads a state and may ask, and nothing it can
/// call marks anything granted — only macOS holding the saved configuration
/// does that.
@MainActor
protocol FilterConsentChecking: AnyObject {
    var state: FilterConsentState { get }
    var latest: DaemonStatus? { get }
    var obstacle: EnforcementTestObstacle? { get }
    var isRequesting: Bool { get }

    /// Asks the daemon to bring the filter configuration up now, putting the
    /// consent alert in front of the person while step 2 explains it. Safe to
    /// call repeatedly; only a consent not yet asked for acts.
    func requestConsent()

    /// Asks again even though Retreat already asked — the way back from
    /// Don't Allow, where the state says waiting and nothing is coming. A
    /// person's press, never called by any loop: macOS re-shows the alert on
    /// the next save attempt, and an automatic cadence would turn that into
    /// alert spam.
    func askAgain()

    /// Re-reads what macOS holds, via the daemon's status.
    func refresh() async
}

/// The real source: the daemon is asked over XPC
/// (`DaemonOperation.armFilterConfiguration`), and the answer is read back
/// from the same `readiness.filterConfigurationIsEnabled` every other surface
/// trusts — what macOS holds, never what Retreat asked for (issue #88).
@MainActor
@Observable
final class DaemonFilterConsentSource: FilterConsentChecking {
    private(set) var state: FilterConsentState = .notYetAsked

    private let authority: any CommitmentAuthorityClient
    private let adopt: (DaemonStatus) -> Void
    private let session: DaemonSession
    private var requestedAt: ContinuousClock.Instant?
    private(set) var isRequesting = false
    private(set) var latest: DaemonStatus?
    private(set) var obstacle: EnforcementTestObstacle?
    private var generation = 0

    init(
        authority: any CommitmentAuthorityClient, session: DaemonSession,
        adopt: @escaping (DaemonStatus) -> Void = { _ in }
    ) {
        self.session = session
        self.authority = authority
        self.adopt = adopt
    }

    /// Only a connection failure *before* asking the daemon may retry on
    /// its own. A timeout after sending can mean an alert is still open.
    func requestConsent() { requestConsent(retrying: false) }

    private func requestConsent(retrying: Bool) {
        guard state == .notYetAsked, !isRequesting else { return }
        generation += 1
        isRequesting = true
        state = .waiting
        obstacle = nil
        Task {
            defer { isRequesting = false }
            for delay in [Duration.zero, .milliseconds(500), .seconds(2)] {
                if delay > .zero { try? await Task.sleep(for: delay) }
                do {
                    let status = try await session.announce()
                    record(status)
                    guard status.compatibility?.isCompatibleWithClient == true,
                        status.commitment == .idle, !state.isGranted,
                        retrying || status.readiness.configurationFailure == nil else { return }
                    break
                } catch {
                    let failure = DaemonError.mapping(error)
                    if case .daemonUnavailable = failure, delay < .seconds(2) { continue }
                    report(failure)
                    return
                }
            }
            do {
                // The daemon starts the save asynchronously, so the first
                // reply can legitimately still describe a disabled filter.
                requestedAt = .now
                record(try await authority.armFilterConfiguration())
            } catch {
                report(DaemonError.mapping(error))
            }
        }
    }

    func askAgain() {
        guard state == .waiting, !isRequesting else { return }
        state = .notYetAsked
        requestConsent(retrying: true)
    }

    func refresh() async {
        guard !isRequesting else { return }
        generation += 1
        let token = generation
        do {
            let status = try await authority.status()
            guard token == generation else { return }
            record(status)
        } catch {
            guard token == generation else { return }
            report(DaemonError.mapping(error))
        }
    }

    private func report(_ failure: DaemonError) {
        latest = nil
        obstacle = DaemonEnforcementTest.obstacle(for: failure, evidence: .detected())
        if state == .granted { state = .waiting }
    }

    private func record(_ status: DaemonStatus) {
        latest = status
        adopt(status)
        guard status.compatibility?.isCompatibleWithClient == true else {
            obstacle = .incompatibleDaemon
            state = .waiting
            return
        }
        if let failure = status.readiness.configurationFailure {
            state = .waiting
            obstacle = switch failure {
            case .permissionDenied: .filterPermissionDenied
            case .disabled: .filterNotArmed
            case .unavailable: .filterUnavailable
            }
        } else if status.readiness.filterConfigurationIsEnabled {
            state = .granted
            requestedAt = nil
            obstacle = nil
        } else if state == .granted || requestedAt.map({ $0.duration(to: .now) > .seconds(30) }) == true {
            state = .waiting
            obstacle = .filterNotArmed
        }
    }
}

/// A consent source that reports what it is told and asks nothing of any
/// daemon — previews and tests.
///
/// Defaults to ``FilterConsentState/notYetAsked``: a stub that started out
/// granted would let a surface be built against a consent nobody gave.
@MainActor
@Observable
final class StubFilterConsent: FilterConsentChecking {
    var state: FilterConsentState
    var latest: DaemonStatus?
    var obstacle: EnforcementTestObstacle?
    var isRequesting = false

    /// How many times consent was asked for, so a test can assert the step
    /// asks exactly when the approvals it depends on are in.
    private(set) var requests = 0

    init(state: FilterConsentState = .notYetAsked) {
        self.state = state
    }

    func requestConsent() {
        // The same guard the real source keeps, so a test counting requests
        // measures asks of macOS rather than ticks of the watch loop.
        guard state == .notYetAsked else { return }
        requests += 1
        state = .waiting
    }

    func askAgain() {
        guard state == .waiting else { return }
        requests += 1
    }

    func refresh() async {}
}
