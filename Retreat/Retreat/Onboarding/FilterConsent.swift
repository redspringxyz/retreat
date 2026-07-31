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
    private var isRequesting = false

    nonisolated init(authority: any CommitmentAuthorityClient) {
        self.authority = authority
    }

    func requestConsent() {
        guard state == .notYetAsked, !isRequesting else { return }
        isRequesting = true
        // Asked is a fact the moment the request goes out, and it is all
        // `waiting` claims. A request the daemon turns out not to answer —
        // not installed yet, or a daemon from before this operation existed —
        // steps back to notYetAsked so the watch loop asks again rather than
        // waiting on a save nobody is attempting.
        state = .waiting
        Task { [weak self] in
            do {
                let status = try await self?.authority.armFilterConfiguration()
                self?.adopt(status)
            } catch {
                self?.state = .notYetAsked
            }
            self?.isRequesting = false
        }
    }

    func askAgain() {
        guard state == .waiting, !isRequesting else { return }
        state = .notYetAsked
        requestConsent()
    }

    func refresh() async {
        adopt(try? await authority.status())
    }

    /// Adopts one status. Enabled is granted; not enabled changes nothing on
    /// its own — a save can be legitimately in flight behind the alert, and
    /// only a request that *errored* walks `waiting` back.
    ///
    /// `granted` does step down when the daemon stops reporting the
    /// configuration: evidence that has gone is evidence Retreat no longer
    /// has, the same rule the component rows keep.
    private func adopt(_ status: DaemonStatus?) {
        guard let status else { return }
        if status.readiness.filterConfigurationIsEnabled {
            state = .granted
        } else if state == .granted {
            state = .notYetAsked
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
