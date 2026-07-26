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
            case .systemExtension: "Approved — the network filter is installed."
            case .backgroundItem: "Approved — Retreat’s privileged component can start."
            }
        case .waiting:
            switch component {
            case .systemExtension:
                "Waiting for approval in System Settings ▸ Privacy & Security."
            case .backgroundItem:
                "Waiting for approval in System Settings ▸ General ▸ Login Items & Extensions."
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
            "Usually the Allow button in Privacy & Security wasn’t pressed within the short "
                + "window macOS gives it, or a device-management profile is restricting what this "
                + "Mac may install."
        case .appNotInApplications:
            "macOS only installs a system extension from an app in the Applications folder, so "
                + "Retreat hasn’t asked yet. Nothing has gone wrong — it just can’t ask from where "
                + "it is running."
        case .restartRequired:
            "macOS has accepted Retreat’s system extension and will finish installing it the next "
                + "time this Mac starts up. Until then there is nothing on the network path, so "
                + "Retreat can’t prove anything yet."
        case .unattributed(let code):
            "Retreat can’t name the reason this time. macOS reported code \(code), which doesn’t "
                + "map to anything Retreat knows how to explain."
        }
    }

    var stepsHeading: String { "To fix it:" }

    /// The numbered fix. Always ends by saying detection is still running, so
    /// nobody thinks they have to come back and confirm.
    var steps: [String] {
        switch obstacle {
        case .notAllowed:
            switch component {
            case .systemExtension:
                [
                    "Open System Settings ▸ Privacy & Security.",
                    "Scroll to Security and press Allow next to Retreat.",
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
        case .notAllowed:
            switch component {
            case .systemExtension: .privacyAndSecurity
            case .backgroundItem: .loginItemsAndExtensions
            }
        case .unattributed:
            .loginItemsAndExtensions
        case .appNotInApplications, .restartRequired:
            nil
        }
    }

    /// The primary button's words, naming the pane rather than "System
    /// Settings" wherever the destination is a specific one.
    var openTitle: String? {
        switch destination {
        case .privacyAndSecurity: "Open Privacy & Security"
        case .loginItemsAndExtensions: "Open Login Items & Extensions"
        case .networkExtensions: "Open Network Extensions"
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

#if DEBUG
extension PrivilegedComponentObstacle {
    /// Every obstacle, so the copy sweeps cannot miss one a new case introduces.
    static let allSampleObstacles: [PrivilegedComponentObstacle] = [
        .notAllowed, .appNotInApplications, .restartRequired, .unattributed(code: 4),
    ]
}

extension PrivilegedComponentApproval {
    /// Every approval a row can render.
    static let allSampleApprovals: [PrivilegedComponentApproval] =
        [.notRequested, .waiting, .approved]
        + PrivilegedComponentObstacle.allSampleObstacles.map(PrivilegedComponentApproval.needsRecovery)
}
#endif
