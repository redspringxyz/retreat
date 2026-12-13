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

    static let welcomeTitle = "Block distracting websites"

    /// The three facts that matter, one line each.
    static let chooseFact = "A Commitment blocks the websites you choose for up to 24 hours."

    static let oneWayFact =
        "A Commitment can’t be stopped early or shortened. You can add websites or extend the time."

    /// ADR 0001's resistance boundary as one clause. The full statement keeps a
    /// permanent home in Settings ▸ About, so it can be short here without
    /// being lost.
    static let boundaryFact =
        "Quitting Retreat doesn’t end a Commitment. Recovery\u{00A0}Mode or erasing macOS "
        + "can interrupt blocking."

    static let welcomeFooter = "Setup requires three approvals and a test."

    // MARK: - Step 2 · Approvals

    static let approvalsTitle = "Allow Retreat in System Settings"

    /// The one reassurance about auto-detection. Nothing else repeats it.
    /// Three things: the two components in System Settings, and the
    /// filter-content consent alert the third row waits on.
    static let approvalsSubtitle =
        "Retreat needs three approvals. This list updates automatically."

    static let openSystemSettings = "Open System Settings"

    /// The filter-content consent alert is macOS's, arrives on its own
    /// schedule, and nothing on screen would otherwise say to expect it
    /// (issue #93). The third checklist row shows where that consent *stands*;
    /// this note is the standing instruction that survives the alert floating
    /// over the window.
    static let filterAlertNote =
        "When macOS asks to filter network content, click Allow so Retreat can block websites."

    // MARK: - Step 2 · The filter-content consent row

    /// Named the way the alert itself talks — "filter network content" is
    /// macOS's phrase, and this row exists to be matched to that alert.
    static let consentLabel = "Network filtering"

    /// Before the consent can be asked for: the save that triggers macOS's
    /// alert needs both components approved first.
    static let consentNotYetAsked = "macOS asks after the first two approvals."

    /// While macOS's alert is (or should be) on screen. The row watches; only
    /// the configuration actually saving flips it.
    static let consentWaiting = "Click Allow in the macOS alert."

    /// macOS's own word for what its Allow button granted.
    static let consentGranted = "Allowed"

    /// The way back from Don’t Allow, offered behind the same help disclosure
    /// as the component recoveries. There is no switch in System Settings for
    /// this one — asking macOS to show the alert again is the whole fix.
    static let consentHelp =
        "If you chose Don’t Allow or didn’t see the alert, click Ask Again."

    static let consentAskAgain = "Ask Again"

    /// The progressive-disclosure handle in front of the recovery help. The
    /// fixes live behind it rather than as always-on panels.
    static let approvalHelp = "Approval not appearing?"

    /// What the help says when nothing is stuck: where the approvals live,
    /// in the words the running macOS uses for its own sections
    /// (``SystemSettingsVocabulary``).
    nonisolated static func approvalHelpWaiting(
        onMacOS major: Int = SystemSettingsVocabulary.currentMajorVersion
    ) -> String {
        "Open System Settings ▸ General ▸ Login Items & Extensions. Turn on Retreat under "
            + "Network Extensions and \(SystemSettingsVocabulary.backgroundSection(onMacOS: major)). "
            + "Changes may take a moment to appear."
    }

    /// The brief beat after the last approval lands, so the step doesn't
    /// vanish while someone is still looking at System Settings or the
    /// consent alert.
    static let allApproved = "All approved"

    // MARK: - Step 3 · Test, then ready

    static let testTitle = "Testing website blocking…"

    static let testBody =
        "Retreat briefly blocks a test page and checks whether this Mac can reach it."

    static let readyTitle = "Retreat is ready"

    static let readyBody = "Start a Commitment to block websites."

    static let readyDone = "Done"

    static var openAtLogin: String { SettingsCopy.launchAtLogin }

    /// The failure state's one plain sentence. The cause and any fix live
    /// behind the details disclosure.
    static let testDidNotPassTitle = "Retreat couldn’t verify website blocking"

    static let runTestAgain = "Try Again"

    static let reviewApprovals = "Review Approvals"

    /// The disclosure in front of the diagnostic detail.
    static let detailsHandle = "Test details"

    nonisolated static func cause(_ obstacle: EnforcementTestObstacle) -> String {
        switch obstacle {
        case .extensionNotApproved:
            "Approve website blocking in System Settings, then try again."
        case .filterNotArmed:
            "Network filtering is off. Turn on Retreat in System Settings ▸ Network ▸ VPN & Filters."
        case .filterPermissionDenied:
            "In setup, click Ask Again. When macOS asks to filter network content, click Allow."
        case .filterUnavailable:
            "Retreat couldn’t read the network filtering settings. Try again in a moment."
        case .connectionNotDropped:
            "This Mac reached the test page. Check your VPN or proxy settings and try again."
        case .networkUnavailable:
            "This Mac may be offline. Check your internet connection and try again."
        case .inconclusive:
            "Check your internet connection. If the network requires a sign-in, sign in before trying again."
        case .daemonUnavailable:
            "Retreat couldn’t reach background protection. Wait a moment and try again."
        case .daemonApprovedButNotRunning:
            "Background protection is approved but isn’t responding. Leave it on while Retreat reconnects."
        case .incompatibleDaemon:
            "Retreat and background protection have different versions. After any Commitment "
                + "ends, restart your Mac and open the latest version of Retreat in Applications."
        case .daemonNotAuthorized:
            "Retreat couldn’t verify the identity of its background protection service."
        case .daemonDidNotAnswer:
            "Background protection didn’t respond in time. Try again in a moment. "
                + "If the problem continues, copy diagnostics for support."
        }
    }

    /// The heading over a numbered fix, shared with the approval recovery help
    /// so the two places that offer one cannot word it differently.
    nonisolated static let fixStepsHeading = "Next steps"

    /// The numbered fix, for the obstacles whose remedy is a sequence rather
    /// than a sentence. Empty for every other obstacle: a heading with nothing
    /// under it would promise a fix Retreat does not have.
    nonisolated static func steps(for obstacle: EnforcementTestObstacle) -> [String] {
        switch obstacle {
        case .daemonApprovedButNotRunning:
            [
                "Check that Retreat is enabled in System Settings ▸ General ▸ Login Items & Extensions.",
                "Try again in a moment. If the problem continues, copy diagnostics for support.",
            ]
        case .incompatibleDaemon:
            []
        case .extensionNotApproved, .filterNotArmed, .filterPermissionDenied, .filterUnavailable,
            .connectionNotDropped, .networkUnavailable,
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
            testBody, readyTitle, readyBody, readyDone, openAtLogin,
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
