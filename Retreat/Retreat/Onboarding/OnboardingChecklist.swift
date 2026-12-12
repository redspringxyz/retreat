import Foundation

/// One row of step 2's live-detected checklist (App Map decision #4, Hard
/// States wireframe A1).
///
/// The row carries no action. That is the design: each row flips to approved
/// the instant macOS grants it, and there is deliberately nothing on it for a
/// person to press that would *assert* an approval Retreat has not observed.
struct PrivilegedComponentRow: Hashable, Sendable, Identifiable {
    let component: PrivilegedComponent
    let approval: PrivilegedComponentApproval

    var id: PrivilegedComponent { component }

    /// Named by what it does. The macOS jargon — "system extension",
    /// "background item" — appears only inside System Settings, where macOS
    /// owns it.
    var label: String {
        switch component {
        case .systemExtension: "Website blocking"
        case .backgroundItem: "Background protection"
        }
    }

    /// The row's second line: where the approval stands, in as few words as it
    /// takes.
    var detail: String {
        switch approval {
        case .approved: "Approved"
        case .waiting: "Waiting for approval…"
        case .notRequested: "Retreat asks macOS in a moment."
        case .needsRecovery: "Needs attention — see the steps below."
        }
    }

    /// Where the waiting approval lives, on the row itself — in the words the
    /// running macOS uses (``SystemSettingsVocabulary``).
    ///
    /// The where-to-look used to live only behind "Approval not appearing?",
    /// and the first recorded fresh-install walkthrough never opened it — the
    /// person hunted System Settings by scrolling instead. A row that says it
    /// is waiting can afford to say where. The website-blocking hint also says
    /// the password prompt is coming, so macOS asking to authenticate reads as
    /// expected rather than as an escalation.
    ///
    /// Only while waiting: an answered row's location is history, and a row
    /// not yet requested has nowhere to point.
    nonisolated func locationHint(
        onMacOS major: Int = SystemSettingsVocabulary.currentMajorVersion
    ) -> String? {
        guard approval == .waiting else { return nil }
        switch component {
        case .systemExtension:
            return "Behind the ⓘ next to Network Extensions — macOS asks for your login "
                + "password."
        case .backgroundItem:
            return "Under \(SystemSettingsVocabulary.backgroundSection(onMacOS: major)), "
                + "switch Retreat on."
        }
    }

    var isApproved: Bool { approval.isApproved }

    /// Spoken as one sentence, so VoiceOver hears the state — and the where —
    /// rather than a green circle it cannot see.
    var accessibilityLabel: String {
        guard let hint = locationHint() else { return "\(label). \(detail)" }
        return "\(label). \(detail) \(hint)"
    }

    var everyLine: [String] {
        [label, detail, accessibilityLabel]
            + SystemSettingsVocabulary.sampleMajorVersions.compactMap { locationHint(onMacOS: $0) }
    }
}

/// The third checklist row: macOS's filter-content consent, watched the same
/// way the component rows are watched.
///
/// Rendered with the component rows and living by the same rule — it flips
/// because macOS holds the saved configuration, never because someone said so.
/// It is not a ``PrivilegedComponentRow`` because nothing is installed here:
/// the consent is one alert, its evidence is the daemon's readiness report,
/// and none of the component recovery vocabulary applies to it.
struct FilterConsentRow: Hashable, Sendable {
    let state: FilterConsentState
    var obstacle: EnforcementTestObstacle? = nil

    var label: String { OnboardingCopy.consentLabel }

    var detail: String {
        if obstacle != nil { return "Needs attention" }
        return switch state {
        case .notYetAsked: OnboardingCopy.consentNotYetAsked
        case .waiting: OnboardingCopy.consentWaiting
        case .granted: OnboardingCopy.consentGranted
        }
    }

    /// How the row draws its mark and border — the shared checklist states,
    /// so the three rows read as one list.
    var mark: PrivilegedComponentApproval {
        switch state {
        case .notYetAsked: .notRequested
        case .waiting: .waiting
        case .granted: .approved
        }
    }

    /// Spoken as one sentence, like the component rows.
    var accessibilityLabel: String { "\(label). \(detail)" }

    var everyLine: [String] { [label, detail, accessibilityLabel] }
}

#if DEBUG
    extension FilterConsentState {
        /// Every state the consent row can render, for the copy sweeps.
        static let allSampleStates: [FilterConsentState] = [.notYetAsked, .waiting, .granted]
    }
#endif

/// The denied/stuck recovery panel (Hard States wireframe A2, App Map decision
/// #4: "a distinct recovery panel names the likely cause and how to fix it").
///
/// Inline, under the rows it is about, never a dialog over them — per the App
/// Map's dialog inventory, the setup-incomplete state has "inline recovery paths
/// only". The checklist stays visible beneath it, because the *other* component
/// may still be moving and hiding a live row to explain a stuck one would trade
/// one truth for another. And detection keeps running behind it: ``tryAgainTitle``
/// is a convenience, never the mechanism, because a person who fixes this in
/// System Settings must not have to come back and press anything.
struct PrivilegedComponentRecovery: Hashable, Sendable {
    let component: PrivilegedComponent
    let obstacle: PrivilegedComponentObstacle

    var heading: String {
        switch obstacle {
        case .notAllowed:
            switch component {
            case .systemExtension: "macOS didn’t allow website blocking"
            case .backgroundItem: "macOS didn’t allow background protection"
            }
        case .appNotInApplications:
            "Retreat needs to be in your Applications folder"
        case .extensionNotFound:
            "macOS couldn’t find Retreat’s website blocking"
        case .registrationNotFound:
            "macOS has no record of Retreat’s background protection"
        case .differentBuild:
            "Website blocking needs a matching version"
        case .invalidSignature:
            "macOS couldn’t verify Retreat’s website filter"
        case .timedOut:
            "macOS hasn’t confirmed website blocking"
        case .restartRequired:
            "Restart to finish installing website blocking"
        case .unattributed:
            "macOS didn’t complete the approval"
        }
    }

    /// The likely cause, said plainly. Where Retreat does not know, it says
    /// that instead of inventing one (ui-spec §2 principle 2).
    var body: String {
        switch obstacle {
        case .notAllowed:
            "Usually the Allow button macOS offered wasn’t pressed within the short window it "
                + "gives it, or a device-management profile is restricting what this Mac may "
                + "install."
        case .appNotInApplications:
            "macOS only installs website blocking from an app in the Applications folder, so "
                + "Retreat hasn’t asked yet. Nothing has gone wrong — it just can’t ask from where "
                + "it is running."
        case .extensionNotFound(let code):
            "Website blocking ships inside Retreat, and macOS still reported it as not found "
                + "(code \(code)). Retreat can’t see why from here, so it won’t guess at a reason."
        case .registrationNotFound:
            "Background protection ships inside Retreat, and macOS still reports no usable "
                + "record of it. That can happen when an earlier install from this developer left "
                + "one behind. Retreat can’t tell from here, so it won’t say which."
        case .differentBuild:
            "Retreat can only replace an older version while background protection confirms "
                + "there’s no Commitment running."
        case .invalidSignature(let code):
            "macOS rejected the filter’s signature (code \(code)). This copy of Retreat may be "
                + "damaged or missing Apple’s notarization."
        case .timedOut:
            "The request timed out. Check for a pending approval, then try again."
        case .restartRequired:
            "macOS has accepted Retreat’s website blocking and will finish installing it the "
                + "next time this Mac starts up. Until then Retreat can’t block anything, so it "
                + "can’t prove anything yet."
        case .unattributed(let code):
            "Retreat can’t name the reason this time. macOS reported code \(code), which doesn’t "
                + "map to anything Retreat knows how to explain."
        }
    }

    /// Shared with step 3's numbered fix (``OnboardingCopy/fixStepsHeading``),
    /// so the two surfaces that offer a sequence introduce it the same way.
    var stepsHeading: String { OnboardingCopy.fixStepsHeading }

    /// The numbered fix, in the running macOS's own section names. Always ends
    /// by saying detection is still running, so nobody thinks they have to
    /// come back and confirm.
    var steps: [String] { steps(onMacOS: SystemSettingsVocabulary.currentMajorVersion) }

    /// The fix as a given macOS words it — separated so the sweeps can read
    /// every vocabulary, not only the one the tests happen to run on.
    nonisolated func steps(onMacOS major: Int) -> [String] {
        switch obstacle {
        case .notAllowed:
            switch component {
            case .systemExtension:
                [
                    "Open System Settings ▸ General ▸ Login Items & Extensions.",
                    "Press the ⓘ next to Network Extensions and switch Retreat on.",
                    "Come back here — Retreat notices on its own.",
                ]
            case .backgroundItem:
                [
                    "Open System Settings ▸ General ▸ Login Items & Extensions.",
                    "Under \(SystemSettingsVocabulary.backgroundSection(onMacOS: major)), "
                        + "allow Retreat.",
                    "Come back here — Retreat notices on its own.",
                ]
            }
        case .appNotInApplications:
            [
                "Quit Retreat.",
                "Move Retreat to your Applications folder.",
                "Open it from there — this step picks up where it left off.",
            ]
        case .extensionNotFound:
            // Not a trip to System Settings first, because in this state there
            // is most likely nothing there to look at: macOS lists Network
            // Extensions in that pane only once a network extension has been
            // registered, and nothing of Retreat's has been (issue #58). A
            // restart is the remedy; the pane is worth a look only for what an
            // earlier install may have left behind.
            [
                "Restart this Mac, open Retreat, and press Try again — a restart is what usually "
                    + "clears this.",
                "If macOS says the same thing after that, open System Settings ▸ General ▸ Login "
                    + "Items & Extensions and look for a Network Extensions section. macOS shows "
                    + "that section only once some network extension is registered, so on this Mac "
                    + "there may well be none — and anything under it is left over from an earlier "
                    + "install.",
                "Leave existing entries enabled. If the problem continues, copy diagnostics for support.",
            ]
        case .registrationNotFound:
            [
                "Open System Settings ▸ General ▸ Login Items & Extensions.",
                "Under \(SystemSettingsVocabulary.backgroundSection(onMacOS: major)), look for "
                    + "Retreat — or an older entry from this developer — and switch it on.",
                "Press Try again — Retreat asks macOS to register once more.",
            ]
        case .differentBuild:
            [
                "Open the latest version of Retreat from Applications.",
                "After any Commitment ends, check that background protection is enabled and try again.",
            ]
        case .invalidSignature:
            [
                "Quit Retreat and download a fresh, signed and notarized copy from the developer.",
                "Replace Retreat in Applications and open it again.",
            ]
        case .timedOut:
            [
                "Check Network Extensions in System Settings ▸ General ▸ Login Items & Extensions.",
                "If there’s no pending approval, try again to check the installed version.",
            ]
        case .restartRequired:
            [
                "Restart this Mac when it suits you.",
                "Open Retreat again — setup resumes at this step.",
            ]
        case .unattributed:
            [
                "Open System Settings ▸ General ▸ Login Items & Extensions.",
                "Check whether Retreat is listed and allowed.",
                "Try again — and if it keeps happening, this is worth reporting.",
            ]
        }
    }

    /// The pane the primary button opens, or `nil` when System Settings is not
    /// where the fix is — offering a deep link to a pane that cannot help would
    /// be worse than offering none.
    var destination: SystemSettingsDestination? {
        switch obstacle {
        case .timedOut, .notAllowed, .extensionNotFound, .registrationNotFound, .unattributed:
            .loginItemsAndExtensions
        case .differentBuild, .invalidSignature, .appNotInApplications, .restartRequired:
            nil
        }
    }

    /// The primary button's words, naming the pane rather than "System
    /// Settings" wherever the destination is a specific one.
    var openTitle: String? {
        switch destination {
        case .loginItemsAndExtensions: "Open Login Items & Extensions"
        case nil: nil
        }
    }

    /// The second action. Never "skip", never "continue anyway": the only thing
    /// on offer besides the fix is asking macOS again (ADR 0014).
    var tryAgainTitle: String { "Try again" }

    var everyLine: [String] {
        [heading, body, stepsHeading, tryAgainTitle]
            + SystemSettingsVocabulary.sampleMajorVersions.flatMap { steps(onMacOS: $0) }
            + [openTitle].compactMap { $0 }
    }
}

/// What "Try again" leaves behind: a transient line saying Retreat did ask.
///
/// It exists because the button read as broken on the first real walkthrough
/// (issue #55). Detection never stops, so asking again usually changes nothing,
/// and the panel's equality guard meant nothing on screen moved — a person
/// pressing a button and watching a pixel-identical screen has every reason to
/// conclude the button does nothing.
///
/// What it must never become is an assertion. It reports that Retreat asked and
/// what macOS said, and it cannot mark anything approved: the only thing that
/// flips a row is macOS granting the approval.
enum ApprovalsRecheck: Hashable, Sendable, CaseIterable {
    /// Retreat asked again and macOS said something new — the rows above have
    /// moved, even if this panel is still here.
    case answerChanged

    /// Retreat asked again and macOS said the same thing.
    case answerUnchanged

    var message: String {
        switch self {
        case .answerChanged:
            "Checked just now — macOS answered differently, so the list above has moved."
        case .answerUnchanged:
            "Checked just now — macOS still reports the same thing. Retreat keeps watching."
        }
    }

    var everyLine: [String] { [message] }
}

#if DEBUG
extension PrivilegedComponentObstacle {
    /// Every obstacle, so the copy sweeps cannot miss one a new case introduces.
    static let allSampleObstacles: [PrivilegedComponentObstacle] = [
        .notAllowed, .appNotInApplications, .extensionNotFound(code: 4), .registrationNotFound,
        .restartRequired, .timedOut, .differentBuild, .invalidSignature(code: 8), .unattributed(code: 4),
    ]
}

extension PrivilegedComponentApproval {
    /// Every approval a row can render.
    static let allSampleApprovals: [PrivilegedComponentApproval] =
        [.notRequested, .waiting, .approved]
        + PrivilegedComponentObstacle.allSampleObstacles.map(PrivilegedComponentApproval.needsRecovery)
}
#endif
