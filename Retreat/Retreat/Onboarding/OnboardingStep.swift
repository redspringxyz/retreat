import Foundation

/// The three steps of setup (ux-overhaul wireframes, Setup).
///
/// Linear and resumable, and — this is the part that matters — resumed from
/// *detected* state rather than a stored index (see ``OnboardingResumption``).
/// A stored index would survive a component being turned off later and put
/// someone on the ready screen of a Retreat that can no longer enforce
/// anything.
///
/// There is no separate "done" case: the test's success *is* the completion
/// moment, so the ready state lives on ``enforcementTest``. And there is no
/// case for "skipped". ADR 0014 puts a real proof in front of the first
/// Commitment, so the only way through ``enforcementTest`` is a passing
/// end-to-end validation, and the type system is where that is easiest to keep
/// true.
enum OnboardingStep: Int, Hashable, Sendable, CaseIterable, Comparable {
    /// The three facts that matter: what a Commitment is, that it only grows,
    /// and where Retreat's resistance ends (ADR 0001).
    case welcome = 1

    /// The macOS approval hand-off: a live-detected checklist of the two
    /// privileged components, a persistent deep link into System Settings, and
    /// recovery help behind a disclosure when one is denied or stuck.
    case installAndAuthorize = 2

    /// ADR 0014's end-to-end test, run against the controlled domain through
    /// the real filter path. A pass shows the ready state on this same step —
    /// the test's success is the completion moment.
    case enforcementTest = 3

    nonisolated static var count: Int { OnboardingStep.allCases.count }

    nonisolated var number: Int { rawValue }

    nonisolated static func < (lhs: OnboardingStep, rhs: OnboardingStep) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Where onboarding picks up, worked out from what is true on this Mac right
/// now.
///
/// **Detection, not memory.** The ticket's resumability rule and the App Map's
/// "re-entered only if privileged components are lost" are the same rule read
/// from two directions, and both are satisfied by never storing a step: quitting
/// halfway resumes where the components actually are, and a component approved
/// last week and turned off yesterday puts someone back on step 2 without
/// Retreat needing to have noticed the moment it happened.
enum OnboardingResumption {
    /// The step to open at.
    ///
    /// - Parameters:
    ///   - approvals: what macOS says about each privileged component.
    ///   - consentGranted: whether macOS holds the enabled filter
    ///     configuration — the observable trace of the filter-content consent
    ///     (``FilterConsentState``). Without it the test cannot pass, and
    ///     worse, running it is what used to spring the consent alert over a
    ///     failing check — so a Mac that has the components but not the
    ///     consent resumes at the checklist, where the alert is explained.
    ///   - hasProvenEnforcement: whether the daemon is currently holding a
    ///     passing, fresh end-to-end validation (``EnforcementReadinessReport``).
    ///     With one, the test step opens straight onto the ready state rather
    ///     than proving again what the daemon already holds — and a passing
    ///     check through the real filter path is itself proof the consent was
    ///     granted, so the consent flag is not also required.
    static func step(
        approvals: PrivilegedComponentApprovals,
        consentGranted: Bool,
        hasProvenEnforcement: Bool
    ) -> OnboardingStep {
        if approvals.allAreApproved, consentGranted || hasProvenEnforcement {
            return .enforcementTest
        }
        // Anything other than a Mac that has never been asked means someone is
        // already partway through the hand-off; sending them back to the
        // welcome copy they have read would be the flow forgetting itself.
        return approvals.hasBeenAskedFor ? .installAndAuthorize : .welcome
    }
}
