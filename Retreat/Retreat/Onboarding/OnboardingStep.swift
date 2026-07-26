import Foundation

/// The four steps of onboarding (ui-spec §6, Hard States wireframe A–B).
///
/// Linear and resumable, and — this is the part that matters — resumed from
/// *detected* state rather than a stored index (see ``OnboardingResumption``).
/// A stored index would survive a component being turned off later and put
/// someone on the "Done" screen of a Retreat that can no longer enforce
/// anything.
///
/// There is no fifth case for "skipped". ADR 0014 puts a real proof in front of
/// the first Commitment, so the only way past ``enforcementTest`` is a passing
/// end-to-end validation, and the type system is where that is easiest to keep
/// true.
enum OnboardingStep: Int, Hashable, Sendable, CaseIterable, Comparable {
    /// What a Commitment is, the one-way rule, and the resistance boundary
    /// (ADR 0001, story 63).
    case welcome = 1

    /// The macOS approval hand-off: a live-detected checklist of privileged
    /// components, a persistent deep link into System Settings, and a recovery
    /// panel when one is denied or stuck (App Map decision #4).
    case installAndAuthorize = 2

    /// ADR 0014's end-to-end test, run against the controlled domain through
    /// the real filter path.
    case enforcementTest = 3

    /// Readiness confirmed, the launch-at-login preference offered, and the
    /// hand-off to the Idle main window.
    case done = 4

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
    ///   - hasProvenEnforcement: whether the daemon is currently holding a
    ///     passing, fresh end-to-end validation (``EnforcementReadinessReport``).
    ///     Not durable by design — a restarted daemon has proven nothing — so a
    ///     re-launch lands on the test step and proves it again rather than
    ///     inheriting yesterday's verdict.
    static func step(
        approvals: PrivilegedComponentApprovals,
        hasProvenEnforcement: Bool
    ) -> OnboardingStep {
        if hasProvenEnforcement, approvals.allAreApproved { return .done }
        if approvals.allAreApproved { return .enforcementTest }
        // Anything other than a Mac that has never been asked means someone is
        // already partway through the hand-off; sending them back to the
        // welcome copy they have read would be the flow forgetting itself.
        return approvals.hasBeenAskedFor ? .installAndAuthorize : .welcome
    }
}
