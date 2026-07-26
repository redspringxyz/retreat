import Foundation

/// Every sentence onboarding says.
///
/// In one place for the same reason ``SettingsCopy`` is: the canonical-language
/// sweep and the "no skip anywhere" sweep have to be able to read all of it, and
/// a sentence written as a literal inside a view body is a sentence nothing is
/// checking (ui-spec §3).
enum OnboardingCopy {
    // MARK: - Chrome

    /// The window title carries the step counter — there is no separate
    /// progress component in the wireframe, and adding one would put a second
    /// place for the two to disagree.
    nonisolated static func windowTitle(step: OnboardingStep) -> String {
        "Set up Retreat — \(step.number) of \(OnboardingStep.count)"
    }

    /// Leaving without finishing. Not a skip: the setup gate is still there
    /// afterwards, no Commitment can be started, and the flow resumes where the
    /// components actually are. Someone must be able to put this down.
    static let close = "Close"

    static let continueTitle = "Continue"

    // MARK: - Step 1 · Welcome

    static let welcomeTitle = "Retreat makes Websites unavailable, on purpose."

    static let welcomeSubtitle =
        "Three things worth knowing before you set it up. None of them change once a Commitment "
        + "is running."

    static let commitmentHeading = "A Commitment is a finite period"

    static let commitmentBody =
        "You choose Websites — or a Group of them — and how long, up to 24 hours. Retreat makes "
        + "them unavailable on this Mac, in every browser and every app, until the End Time."

    static let oneWayHeading = "It only goes one way"

    static let oneWayBody =
        "Once a Commitment starts it can be made stricter — more Websites, more time — and that "
        + "is all. It cannot be stopped early, shortened, or narrowed. Not by you, and not by "
        + "Retreat."

    static let boundaryHeading = "Where Retreat’s resistance ends"

    /// ADR 0001 and story 63, said up front rather than discovered later.
    static let boundaryBody =
        "Retreat resists workarounds during normal use of your Mac, including from an "
        + "administrator. It does not survive erasing macOS, starting up in Recovery Mode, or a "
        + "device-management profile removing it. Retreat says so plainly rather than claiming "
        + "more than it can keep."

    static let welcomeNext =
        "Setting up takes two macOS approvals and one end-to-end test that proves this really "
        + "works on this Mac."

    // MARK: - Step 2 · Install & authorize

    static let approvalsTitle = "Approve Retreat’s privileged components"

    static let approvalsSubtitle =
        "Retreat needs two approvals from macOS to make Websites unavailable system-wide. Open "
        + "System Settings and approve each one — this list updates on its own."

    static let openSystemSettings = "Open System Settings"

    static let approvalsAdvanceOnTheirOwn =
        "This step moves on by itself once macOS grants both. There is nothing to come back and "
        + "confirm."

    // MARK: - Step 3 · End-to-end test

    static let testTitle = "Testing real enforcement…"

    static let testBody =
        "Retreat is temporarily making one controlled domain unavailable and checking that the "
        + "connection is actually dropped, through the same path a Commitment uses."

    static let testLogFilterEngaged = "Filter path engaged"

    static let testLogProbing = "Probing the controlled domain…"

    /// The amended ADR 0017, said where it is first relevant. The carve-out is
    /// stated honestly: this check needs the network, so *starting* a
    /// Commitment needs the network, and Retreat refuses rather than starting
    /// one on unproven enforcement.
    static let testNeedsNetwork =
        "This step needs an internet connection, and so does starting a Commitment — Retreat runs "
        + "this same check first, every time, and refuses if it can’t prove the path. A "
        + "Commitment that is already running keeps going with or without a connection."

    static let testPassedTitle = "Enforcement works."

    static let testPassedBody =
        "Retreat watched the real filter path drop a connection to a domain it was making "
        + "unavailable. You can make a Commitment."

    static let testDidNotPassTitle = "The test didn’t pass."

    static let testDidNotPassBody =
        "Retreat couldn’t confirm the connection was dropped, so it won’t offer to take on a "
        + "Commitment yet. Nothing is wrong with your Mac — this is the check doing its job."

    static let likelyCauseHeading = "LIKELY CAUSE"

    /// The only two actions a did-not-pass offers. Neither of them is a way
    /// past it (ADR 0014, story 28).
    static let runTestAgain = "Run test again"

    static let reviewApprovals = "Review approvals"

    nonisolated static func cause(_ obstacle: EnforcementTestObstacle) -> String {
        switch obstacle {
        case .extensionNotApproved:
            "Retreat’s system extension isn’t approved in System Settings, so there is nothing on "
                + "the network path to drop a connection."
        case .filterNotArmed:
            "The system extension is approved, but the filter didn’t come up when Retreat asked "
                + "for it. A macOS update part-way through installing can leave it like this."
        case .connectionNotDropped:
            "The connection went through anyway. Something is carrying traffic around the filter "
                + "— a VPN or a proxy is the usual reason."
        case .networkUnavailable:
            "This Mac couldn’t reach the internet, so “nothing got through” is equally explained "
                + "by a filter that works and a Mac that is offline. Retreat won’t count that as "
                + "proof."
        case .inconclusive:
            "Something answered in the controlled domain’s place — a captive portal or an "
                + "intercepting proxy — or the check couldn’t be completed. Retreat can’t "
                + "attribute the result, so it won’t claim one."
        case .daemonUnavailable:
            "Retreat couldn’t reach the privileged component that holds Commitments. It may not "
                + "have been approved yet."
        case .daemonNotAuthorized:
            "Retreat reached its privileged component but couldn’t establish that it was the "
                + "genuine one, so it didn’t trust what it said."
        }
    }

    // MARK: - Step 4 · Done

    static let doneTitle = "Retreat is ready."

    static let doneBody =
        "Both privileged components are approved, and Retreat proved end to end that it can make "
        + "a Website unavailable on this Mac. Nothing is unavailable yet — that starts when you "
        + "make a Commitment."

    /// Repeated here because Done is the screen someone will remember, and the
    /// pre-Commitment check is the one surprise left (ADR 0017, amended).
    static let doneChecksBeforeEveryCommitment =
        "Retreat runs that same check before every Commitment, so starting one needs an internet "
        + "connection. Once a Commitment is running, it keeps going with or without one."

    static let doneFinish = "Start using Retreat"

    static let launchAtLoginHeading = "One optional preference"

    static var launchAtLogin: String { SettingsCopy.launchAtLogin }

    static var launchAtLoginNote: String { SettingsCopy.launchAtLoginNote }

    // MARK: - The whole corpus

    /// Every line, including the ones only some states reach.
    ///
    /// Assembled here so a rejected synonym cannot hide in the state nobody
    /// previewed — the same discipline ``SettingsCopy/everyLine`` keeps.
    static var everyLine: [String] {
        var lines = [
            close, continueTitle, welcomeTitle, welcomeSubtitle, commitmentHeading, commitmentBody,
            oneWayHeading, oneWayBody, boundaryHeading, boundaryBody, welcomeNext, approvalsTitle,
            approvalsSubtitle, openSystemSettings, approvalsAdvanceOnTheirOwn, testTitle, testBody,
            testLogFilterEngaged, testLogProbing, testNeedsNetwork, testPassedTitle,
            testPassedBody, testDidNotPassTitle, testDidNotPassBody, likelyCauseHeading,
            runTestAgain, reviewApprovals, doneTitle, doneBody, doneChecksBeforeEveryCommitment,
            doneFinish, launchAtLoginHeading, launchAtLogin, launchAtLoginNote,
        ]
        lines.append(contentsOf: OnboardingStep.allCases.map(windowTitle(step:)))
        lines.append(contentsOf: EnforcementTestObstacle.allCases.map(cause))
        return lines
    }
}
