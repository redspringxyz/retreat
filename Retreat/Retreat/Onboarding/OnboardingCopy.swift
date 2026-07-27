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
        "Setting up takes two macOS approvals and a quick test that proves this really works on "
        + "this Mac."

    // MARK: - Step 2 · Install & authorize

    static let approvalsTitle = "Approve Retreat in System Settings"

    static let approvalsSubtitle =
        "Retreat needs two approvals from macOS to make Websites unavailable system-wide. Open "
        + "System Settings and approve each one — this list updates on its own."

    static let openSystemSettings = "Open System Settings"

    static let approvalsAdvanceOnTheirOwn =
        "This step moves on by itself once macOS grants both. There is nothing to come back and "
        + "confirm."

    /// The filter-content consent alert is macOS's, arrives on its own
    /// schedule — the first time Retreat's daemon saves its filter
    /// configuration — and nothing on screen said to expect it, so it landed
    /// as a surprise instead of a step (issue #93). Named here so Allow reads
    /// as part of the setup it is.
    static let approvalsFilterAlertComing =
        "macOS will also ask on its own — an alert saying “Retreat Commitment Authority” would "
        + "like to filter network content. Choose Allow: that filter is how Retreat makes "
        + "Websites unavailable."

    // MARK: - Step 3 · End-to-end test

    static let testTitle = "Testing that blocking works…"

    static let testBody =
        "Retreat is briefly blocking one of its own test domains and checking that this Mac "
        + "really can’t reach it — the same way a Commitment blocks a Website."

    static let testLogFilterEngaged = "Blocking switched on"

    static let testLogProbing = "Trying to reach the test domain…"

    /// The amended ADR 0017, said where it is first relevant. The carve-out is
    /// stated honestly: this check needs the network, so *starting* a
    /// Commitment needs the network, and Retreat refuses rather than starting
    /// one on unproven enforcement.
    static let testNeedsNetwork =
        "This step needs an internet connection, and so does starting a Commitment — Retreat runs "
        + "this same check first, every time, and refuses if it can’t prove blocking works. A "
        + "Commitment that is already running keeps going with or without a connection."

    static let testPassedTitle = "Blocking works."

    static let testPassedBody =
        "Retreat blocked a test domain and confirmed this Mac couldn’t reach it. You can make a "
        + "Commitment."

    static let testDidNotPassTitle = "The test didn’t pass."

    static let testDidNotPassBody =
        "Retreat couldn’t confirm the test domain was blocked, so it won’t offer to take on a "
        + "Commitment yet. Nothing is wrong with your Mac — this is the check doing its job."

    static let likelyCauseHeading = "LIKELY CAUSE"

    /// The only two actions a did-not-pass offers. Neither of them is a way
    /// past it (ADR 0014, story 28).
    static let runTestAgain = "Run test again"

    static let reviewApprovals = "Review approvals"

    nonisolated static func cause(_ obstacle: EnforcementTestObstacle) -> String {
        switch obstacle {
        case .extensionNotApproved:
            "Retreat’s system extension isn’t approved in System Settings yet, so macOS isn’t "
                + "letting Retreat block anything."
        case .filterNotArmed:
            "The system extension is approved, but blocking didn’t switch on when Retreat asked. "
                + "A macOS update part-way through installing can leave it like this."
        case .connectionNotDropped:
            "This Mac reached the test domain anyway. Something is carrying traffic around "
                + "Retreat — a VPN or a proxy is the usual reason."
        case .networkUnavailable:
            "This Mac couldn’t reach the internet, so “nothing got through” is equally explained "
                + "by blocking that works and a Mac that is offline. Retreat won’t count that as "
                + "proof."
        case .inconclusive:
            "Something answered in the test domain’s place — a captive portal or a proxy — or "
                + "the check couldn’t finish. Retreat can’t tell what happened, so it won’t claim "
                + "a result."
        case .daemonUnavailable:
            // No longer "it may not be approved yet". A background item that is
            // not approved sends the flow back to step 2 on its own, so that
            // sentence was mostly said to people whose approval was already
            // granted — and it sent them to look at a switch that was on
            // (issue #79). What is left is two honest possibilities and no way
            // to tell them apart from here.
            "Retreat couldn’t reach its background item — the part that keeps Commitments "
                + "running. That happens while macOS is still bringing it up, and also when this "
                + "copy of Retreat is missing part of itself. Retreat can’t tell which from here, "
                + "so running the test again is the first thing to try."
        case .daemonApprovedButNotRunning:
            // Four sentences, in the order they are useful: what is true, what
            // Retreat already tried on its own (issue #93's automatic
            // re-bootstrap), the usual reason, and where the fix starts. The
            // hedge stays load-bearing — the app cannot read macOS's record of
            // the background item, so the reason stays a likelihood
            // (ui-spec §2).
            "Nothing answered, and there is nothing here to approve: macOS reports Retreat’s "
                + "background item as approved, and Retreat’s own copy of it is in place. Retreat "
                + "tried re-registering it and asked again — nothing answered then either. "
                + "Usually that means macOS’s record of the background item needs a fresh start. "
                + "Retreat can’t read that record to be certain — the steps below start with the "
                + "lightest way to give it one."
        case .daemonNotAuthorized:
            "Retreat couldn’t confirm it was talking to its own background item, so it didn’t "
                + "trust the answer."
        case .daemonDidNotAnswer:
            "Retreat’s background item took the request and never answered, so the test didn’t "
                + "run. macOS can have it registered and still be unable to start it; restarting "
                + "this Mac is the usual repair."
        }
    }

    /// The heading over a numbered fix, shared with the approval recovery panels
    /// so the two places that offer one cannot word it differently.
    nonisolated static let fixStepsHeading = "To fix it:"

    /// The numbered fix, for the obstacles whose remedy is a sequence rather
    /// than a sentence. Empty for every other obstacle: a heading with nothing
    /// under it would promise a fix Retreat does not have.
    ///
    /// Only one obstacle has one today — issue #79's and #93's recovery,
    /// lightest first. The System Settings toggle re-bootstraps the
    /// registration by another hand than the one Retreat already tried, and
    /// issue #93's log timeline showed it clearing the state, consent prompt
    /// and all. The full cycle stays as the last resort, because nothing
    /// shorter was observed to clear a record that still names a replaced copy
    /// of Retreat — uninstall-and-relaunch alone does not; the restart is what
    /// makes macOS let go of the record (`docs/distribution.md` § Upgrading
    /// across the daemon's move into its wrapper).
    nonisolated static func steps(for obstacle: EnforcementTestObstacle) -> [String] {
        switch obstacle {
        case .daemonApprovedButNotRunning:
            [
                "In System Settings ▸ General ▸ Login Items & Extensions, switch Retreat off "
                    + "and back on. If macOS asks about filtering network content, choose Allow. "
                    + "Then run this test again.",
                "If nothing changes: in Retreat, open Settings ▸ About and choose Uninstall "
                    + "Retreat… Run it to the end, including the Terminal command it hands you.",
                "Quit Retreat, drag it to the Trash, and empty the Trash.",
                "Restart this Mac — the restart is what makes macOS let go of its old record.",
                "Install Retreat again and open it from your Applications folder. This test runs "
                    + "again on its own.",
            ]
        case .extensionNotApproved, .filterNotArmed, .connectionNotDropped, .networkUnavailable,
            .inconclusive, .daemonUnavailable, .daemonNotAuthorized, .daemonDidNotAnswer:
            []
        }
    }

    // MARK: - Step 4 · Done

    static let doneTitle = "Retreat is ready."

    static let doneBody =
        "macOS has approved Retreat, and the test proved it can make a Website unavailable on "
        + "this Mac. Nothing is unavailable yet — that starts when you make a Commitment."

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
            approvalsSubtitle, openSystemSettings, approvalsAdvanceOnTheirOwn,
            approvalsFilterAlertComing, testTitle, testBody,
            testLogFilterEngaged, testLogProbing, testNeedsNetwork, testPassedTitle,
            testPassedBody, testDidNotPassTitle, testDidNotPassBody, likelyCauseHeading,
            runTestAgain, reviewApprovals, doneTitle, doneBody, doneChecksBeforeEveryCommitment,
            doneFinish, launchAtLoginHeading, launchAtLogin, launchAtLoginNote, fixStepsHeading,
        ]
        lines.append(contentsOf: OnboardingStep.allCases.map(windowTitle(step:)))
        lines.append(contentsOf: EnforcementTestObstacle.allCases.map(cause))
        lines.append(contentsOf: EnforcementTestObstacle.allCases.flatMap(steps(for:)))
        return lines
    }
}
