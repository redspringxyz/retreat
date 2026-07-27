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

    var label: String {
        switch component {
        case .systemExtension: "System extension"
        case .backgroundItem: "Background item"
        }
    }

    /// The row's second line: what is true, and where the person is if they are
    /// not here.
    var detail: String {
        switch approval {
        case .approved:
            switch component {
            case .systemExtension: "Approved — the part that blocks Websites is installed."
            case .backgroundItem: "Approved — the part that keeps Commitments running can start."
            }
        case .waiting:
            // Both approvals live in one pane on macOS 15, so both rows name it
            // — and then name the row within it, because "Login Items &
            // Extensions" is a long pane to arrive at without knowing what to
            // look for.
            switch component {
            case .systemExtension:
                "Waiting for approval in System Settings ▸ General ▸ Login Items & Extensions ▸ "
                    + "Network Extensions."
            case .backgroundItem:
                "Waiting for approval in System Settings ▸ General ▸ Login Items & Extensions ▸ "
                    + "Allow in the Background."
            }
        case .notRequested:
            switch component {
            case .systemExtension:
                "Retreat asks macOS for this as soon as this step opens."
            case .backgroundItem:
                "Retreat registers this with macOS as soon as this step opens."
            }
        case .needsRecovery:
            "Needs a hand — the fix is below."
        }
    }

    var isApproved: Bool { approval.isApproved }

    /// Whether the row shows the live badge. Only while waiting: a badge on an
    /// approved row would suggest something is still in motion.
    var isWatching: Bool { approval.isWatching }

    /// What the badge says, or `nil` when there is nothing to watch for.
    var watchingBadge: String? { isWatching ? "watching…" : nil }

    /// Spoken as one sentence, so VoiceOver hears the state rather than a green
    /// circle it cannot see.
    var accessibilityLabel: String { "\(label). \(detail)" }

    var everyLine: [String] { [label, detail, accessibilityLabel] + [watchingBadge].compactMap { $0 } }
}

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
            case .systemExtension: "macOS didn’t allow the system extension"
            case .backgroundItem: "macOS didn’t allow Retreat’s background item"
            }
        case .appNotInApplications:
            "Retreat needs to be in your Applications folder"
        case .extensionNotFound:
            "macOS couldn’t find Retreat’s system extension"
        case .registrationNotFound:
            "macOS has no record of Retreat’s background item"
        case .restartRequired:
            "Restart to finish installing the system extension"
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
            "macOS only installs a system extension from an app in the Applications folder, so "
                + "Retreat hasn’t asked yet. Nothing has gone wrong — it just can’t ask from where "
                + "it is running."
        case .extensionNotFound(let code):
            "The system extension ships inside Retreat, and macOS still reported it as not found "
                + "(code \(code)). Retreat can’t see why from here, so it won’t guess at a reason."
        case .registrationNotFound:
            "The background item ships inside Retreat, and macOS still reports no usable record "
                + "of it. That can happen when an earlier install from this developer left one "
                + "behind. Retreat can’t tell from here, so it won’t say which."
        case .restartRequired:
            "macOS has accepted Retreat’s system extension and will finish installing it the next "
                + "time this Mac starts up. Until then Retreat can’t block anything, so it can’t "
                + "prove anything yet."
        case .unattributed(let code):
            "Retreat can’t name the reason this time. macOS reported code \(code), which doesn’t "
                + "map to anything Retreat knows how to explain."
        }
    }

    /// Shared with step 3's numbered fix (``OnboardingCopy/fixStepsHeading``),
    /// so the two surfaces that offer a sequence introduce it the same way.
    var stepsHeading: String { OnboardingCopy.fixStepsHeading }

    /// The numbered fix. Always ends by saying detection is still running, so
    /// nobody thinks they have to come back and confirm.
    var steps: [String] {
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
                    "Under Allow in the Background, allow Retreat.",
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
                "If the section is there, press its ⓘ, remove the Retreat entry, and press Try "
                    + "again. Retreat notices on its own either way — and if macOS keeps saying "
                    + "this, it is worth reporting.",
            ]
        case .registrationNotFound:
            [
                "Open System Settings ▸ General ▸ Login Items & Extensions.",
                "Under Allow in the Background, look for Retreat — or an older entry from this "
                    + "developer — and switch it on.",
                "Press Try again — Retreat asks macOS to register once more.",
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
        case .notAllowed, .extensionNotFound, .registrationNotFound, .unattributed:
            .loginItemsAndExtensions
        case .appNotInApplications, .restartRequired:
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
        [heading, body, stepsHeading, tryAgainTitle] + steps + [openTitle].compactMap { $0 }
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
        .restartRequired, .unattributed(code: 4),
    ]
}

extension PrivilegedComponentApproval {
    /// Every approval a row can render.
    static let allSampleApprovals: [PrivilegedComponentApproval] =
        [.notRequested, .waiting, .approved]
        + PrivilegedComponentObstacle.allSampleObstacles.map(PrivilegedComponentApproval.needsRecovery)
}
#endif
