import Foundation

/// Every sentence onboarding says.
///
/// In one place for the same reason ``SettingsCopy`` is: the canonical-language
/// sweep and the "no skip anywhere" sweep have to be able to read all of it, and
/// a sentence written as a literal inside a view body is a sentence nothing is
/// checking.
///
/// The register is the redesign's (docs/design/ux-overhaul/wireframes.html):
/// each fact is said once, in plain words, at the moment it matters. The
/// components are named by what they do — "website blocking" and "background
/// protection" — and macOS's own nouns appear only where macOS shows them.
enum OnboardingCopy {
    // MARK: - Chrome

    /// The window's title while setup is its content. Progress needs no
    /// counter: three short steps advance on their own.
    static let windowTitle = "Set Up Retreat"

    static let continueTitle = "Continue"

    // MARK: - Step 1 · Welcome

    static let welcomeTitle = "Block distracting websites,\nfor as long as you choose."

    /// The three facts that matter, one line each.
    static let chooseFact = "Choose websites and a duration — up to 24 hours."

    static let oneWayFact =
        "Once started, a Commitment can’t be stopped early or shortened. It can only grow."

    /// ADR 0001's resistance boundary as one clause. The full statement keeps a
    /// permanent home in Settings ▸ About, so it can be short here without
    /// being lost.
    static let boundaryFact =
        "It holds through normal use of your Mac — but not through erasing macOS or "
        + "Recovery\u{00A0}Mode."

    static let welcomeFooter = "Setup takes three approvals and a quick test."

    // MARK: - Step 2 · Approvals

    static let approvalsTitle = "Allow Retreat in System Settings"

    /// The one reassurance about auto-detection. Nothing else repeats it.
    /// Three things: the two components in System Settings, and the
    /// filter-content consent alert the third row waits on.
    static let approvalsSubtitle =
        "macOS asks you to approve three things. This list updates by itself."

    static let openSystemSettings = "Open System Settings"

    /// The filter-content consent alert is macOS's, arrives on its own
    /// schedule, and nothing on screen would otherwise say to expect it
    /// (issue #93). The third checklist row shows where that consent *stands*;
    /// this note is the standing instruction that survives the alert floating
    /// over the window.
    static let filterAlertNote =
        "macOS will also ask about filtering network content — choose Allow. That’s how "
        + "blocking works."

    // MARK: - Step 2 · The filter-content consent row

    /// Named the way the alert itself talks — "filter network content" is
    /// macOS's phrase, and this row exists to be matched to that alert.
    static let consentLabel = "Network filtering"

    /// Before the consent can be asked for: the save that triggers macOS's
    /// alert needs both components approved first.
    static let consentNotYetAsked = "macOS asks about this once the approvals above are in."

    /// While macOS's alert is (or should be) on screen. The row watches; only
    /// the configuration actually saving flips it.
    static let consentWaiting = "Waiting for you to choose Allow…"

    /// macOS's own word for what its Allow button granted.
    static let consentGranted = "Allowed"

    /// The way back from Don’t Allow, offered behind the same help disclosure
    /// as the component recoveries. There is no switch in System Settings for
    /// this one — asking macOS to show the alert again is the whole fix.
    static let consentHelp =
        "If you chose Don’t Allow — or no alert appeared — Retreat can ask macOS to show "
        + "it again."

    static let consentAskAgain = "Ask again"

    /// The progressive-disclosure handle in front of the recovery help. The
    /// fixes live behind it rather than as always-on panels.
    static let approvalHelp = "Approval not appearing?"

    /// What the help says when nothing is stuck: where the approvals live,
    /// in the words the running macOS uses for its own sections
    /// (``SystemSettingsVocabulary``).
    nonisolated static func approvalHelpWaiting(
        onMacOS major: Int = SystemSettingsVocabulary.currentMajorVersion
    ) -> String {
        "Both approvals live in System Settings ▸ General ▸ Login Items & Extensions — "
            + "website blocking under Network Extensions, background protection under "
            + "\(SystemSettingsVocabulary.backgroundSection(onMacOS: major)). Give macOS a "
            + "moment after switching one on."
    }

    /// The brief beat after the last approval lands, so the step doesn't
    /// vanish while someone is still looking at System Settings or the
    /// consent alert.
    static let allApproved = "All approved"

    // MARK: - Step 3 · Test, then ready

    static let testTitle = "Checking that blocking works…"

    static let testBody =
        "Retreat briefly blocks one of its own test pages and makes sure this Mac can’t "
        + "reach it."

    static let readyTitle = "Retreat is ready."

    static let readyBody = "Nothing is blocked yet — that begins with your first Commitment."

    static let readyDone = "Done"

    static var openAtLogin: String { SettingsCopy.launchAtLogin }

    /// The one caveat the preference needs, stated where the checkbox is.
    static let openAtLoginNote = "Blocking never depends on this — it only affects what you see."

    /// The failure state's one plain sentence. The cause and any fix live
    /// behind the details disclosure.
    static let testDidNotPassTitle = "Retreat couldn’t confirm blocking works yet."

    static let runTestAgain = "Try Again"

    static let reviewApprovals = "Review Approvals"

    /// The disclosure in front of the diagnostic detail.
    static let detailsHandle = "What Retreat found"

    nonisolated static func cause(_ obstacle: EnforcementTestObstacle) -> String {
        switch obstacle {
        case .extensionNotApproved:
            "Website blocking isn’t approved in System Settings yet, so macOS isn’t letting "
                + "Retreat block anything."
        case .filterNotArmed:
            "Website blocking is approved, but it didn’t switch on when Retreat asked. A macOS "
                + "update part-way through installing can leave it like this."
        case .connectionNotDropped:
            "This Mac reached the test page anyway. Something is carrying traffic around "
                + "Retreat — a VPN or a proxy is the usual reason."
        case .networkUnavailable:
            "This Mac couldn’t reach the internet, so “nothing got through” is equally explained "
                + "by blocking that works and a Mac that is offline. Retreat won’t count that as "
                + "proof."
        case .inconclusive:
            "Something answered in the test page’s place — a captive portal or a proxy — or "
                + "the check couldn’t finish. Retreat can’t tell what happened, so it won’t claim "
                + "a result."
        case .daemonUnavailable:
            // Two honest possibilities and no way to tell them apart from here
            // (issue #79).
            "Retreat couldn’t reach its background protection — the part that keeps a "
                + "Commitment running. That happens while macOS is still bringing it up, and "
                + "also when this copy of Retreat is missing part of itself. Running the check "
                + "again is the first thing to try."
        case .daemonApprovedButNotRunning:
            // What is true, what Retreat already tried on its own (issue #93's
            // automatic re-bootstrap), the usual reason, and where the fix
            // starts. The hedge stays load-bearing — the app cannot read
            // macOS's record of the registration.
            "Nothing answered, and there is nothing here to approve: macOS reports background "
                + "protection as approved, and Retreat’s own copy of it is in place. Retreat "
                + "tried re-registering it and asked again — nothing answered then either. "
                + "Usually that means macOS’s record needs a fresh start. Retreat can’t read "
                + "that record to be certain — the steps below start with the lightest way to "
                + "give it one."
        case .daemonNotAuthorized:
            "Retreat couldn’t confirm it was talking to its own background protection, so it "
                + "didn’t trust the answer."
        case .daemonDidNotAnswer:
            "Background protection took the request and never answered. macOS can have it "
                + "approved and still be unable to start it; restarting this Mac is the usual "
                + "repair."
        }
    }

    /// The heading over a numbered fix, shared with the approval recovery help
    /// so the two places that offer one cannot word it differently.
    nonisolated static let fixStepsHeading = "To fix it:"

    /// The numbered fix, for the obstacles whose remedy is a sequence rather
    /// than a sentence. Empty for every other obstacle: a heading with nothing
    /// under it would promise a fix Retreat does not have.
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
                "Install Retreat again and open it from your Applications folder. This test "
                    + "runs again on its own.",
            ]
        case .extensionNotApproved, .filterNotArmed, .connectionNotDropped, .networkUnavailable,
            .inconclusive, .daemonUnavailable, .daemonNotAuthorized, .daemonDidNotAnswer:
            []
        }
    }

    // MARK: - The whole corpus

    /// Every line, including the ones only some states reach.
    ///
    /// Assembled here so a rejected synonym cannot hide in the state nobody
    /// previewed — the same discipline ``SettingsCopy/everyLine`` keeps.
    static var everyLine: [String] {
        var lines = [
            windowTitle, continueTitle, welcomeTitle, chooseFact, oneWayFact,
            boundaryFact, welcomeFooter, approvalsTitle, approvalsSubtitle, openSystemSettings,
            filterAlertNote, approvalHelp, allApproved, testTitle,
            consentLabel, consentNotYetAsked, consentWaiting, consentGranted,
            consentHelp, consentAskAgain,
            testBody, readyTitle, readyBody, readyDone, openAtLogin, openAtLoginNote,
            testDidNotPassTitle, runTestAgain, reviewApprovals, detailsHandle, fixStepsHeading,
        ]
        // Both vocabularies, not just the running Mac's — a rejected term could
        // otherwise hide in the sentence only the other macOS shows.
        lines.append(
            contentsOf: SystemSettingsVocabulary.sampleMajorVersions.map {
                approvalHelpWaiting(onMacOS: $0)
            }
        )
        lines.append(contentsOf: EnforcementTestObstacle.allCases.map(cause))
        lines.append(contentsOf: EnforcementTestObstacle.allCases.flatMap(steps(for:)))
        return lines
    }
}
