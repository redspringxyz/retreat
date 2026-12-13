import Foundation
import RetreatCore
import RetreatIPC

/// The refusal a person meets when they ask to uninstall during a Commitment
/// (ADR 0001, story 61).
struct UninstallRefusalNotice: Hashable, Sendable {
    let title: String
    let body: String
    let acknowledgeTitle: String
}

/// The question asked before anything is taken off the Mac.
struct UninstallPrompt: Hashable, Sendable {
    let title: String
    let body: String
    let confirmTitle: String
    let cancelTitle: String
}

/// What was done, what is left, and how to finish.
struct UninstallCompletion: Hashable, Sendable {
    let title: String
    let body: String
    let copyCommandTitle: String
    let command: String
    let doneTitle: String
}

/// Every sentence the uninstall says, in one place, so the canonical-language
/// sweep can read all of it — the arrangement ``SettingsCopy`` and
/// ``UpdateCopy`` use.
///
/// **Tone.** ADR 0001's boundary is stated plainly rather than implied: Retreat
/// refuses removal during a Commitment, and it says when removal becomes
/// available instead of pretending the control is missing. There is no wireframe
/// for these dialogs — `Wireframes - Dialogs.dc.html` predates the uninstall
/// work — so they are added to ui-spec §10's inventory for design to draw.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
enum UninstallCopy {
    // MARK: - The entry point

    static let menuItem = "Uninstall Retreat…"

    static let settingsNote =
        "Uninstalling deletes your websites and groups. You can uninstall Retreat when no Commitment is active."

    // MARK: - The refusal

    static let refusalAcknowledge = "OK"

    static func refusal(
        _ cause: UninstallRefusalCause,
        asOf now: Date = .now,
        formatter: ProjectedEndTimeFormatter = ProjectedEndTimeFormatter()
    ) -> UninstallRefusalNotice {
        switch cause {
        case .commitmentActive(let endsAt):
            return UninstallRefusalNotice(
                title: "Retreat can’t be uninstalled during a Commitment",
                body: """
                    You can uninstall Retreat after your Commitment ends \(formatter.text(for: endsAt, asOf: now)). \
                    \(ProjectedEndTimeFormatter.poweredOffCaveat)
                    """,
                acknowledgeTitle: refusalAcknowledge
            )

        case .enforcementStateUnknown:
            // No End Time is named, because Retreat does not have one. This is
            // the honest shape of "no answer" (ui-spec §2 principle 2).
            return UninstallRefusalNotice(
                title: "Retreat can’t be uninstalled right now",
                body: """
                    Retreat can’t confirm whether a Commitment is active. Nothing was removed. \
                    Try again in a moment.
                    """,
                acknowledgeTitle: refusalAcknowledge
            )
        }
    }

    // MARK: - The confirmation

    static let prompt = UninstallPrompt(
        title: "Uninstall Retreat?",
        body: """
            Uninstalling deletes your websites and groups and removes Retreat’s website filter and \
            background protection. To finish, run a command in Terminal as an administrator, then \
            move Retreat to the Trash.
            """,
        confirmTitle: "Uninstall",
        cancelTitle: "Cancel"
    )

    // MARK: - What happened

    static let copyCommand = "Copy Command"

    static let done = "Done"

    /// The last dialog: what came off, what a person still has to do, and the
    /// one command that needs an administrator.
    ///
    /// Every unfinished step is named. An uninstall that says it is done when a
    /// component is still installed would be the same dishonesty ui-spec §2
    /// forbids about enforcement.
    static func completion(for outcome: UninstallOutcome) -> UninstallCompletion {
        var lines: [String] = []

        lines.append(
            outcome.systemExtensionProblem.map {
                "Website blocking is still installed. \($0)\n"
                    + "You can turn it off in System Settings ▸ General ▸ Login Items & Extensions "
                    + "▸ Network Extensions."
            } ?? "Website blocking is off."
        )

        if outcome.systemExtensionProblem != nil || outcome.daemonProblem != nil {
            if let problem = outcome.daemonProblem {
                lines.append("Background protection is still registered. \(problem)")
            }
            lines.append("Your websites and groups are still on this Mac. Resolve the issue and try uninstalling again.")
            return UninstallCompletion(
                title: "Retreat is partly uninstalled", body: lines.joined(separator: "\n\n"),
                copyCommandTitle: copyCommand, command: "", doneTitle: done
            )
        }
        lines.append("Background protection has been removed.")

        lines.append(
            outcome.collectionProblem.map {
                "Retreat couldn’t delete your websites and groups. \($0)"
            } ?? "Your websites and groups have been deleted."
        )

        lines.append(
            """
            Run this command in Terminal as an administrator to remove the protected Commitment records. \
            Then move Retreat to the Trash.
            """
        )

        return UninstallCompletion(
            title: outcome.isCompleteSoFar
                ? "Finish uninstalling Retreat"
                : "Retreat is partly uninstalled",
            body: lines.joined(separator: "\n\n"),
            copyCommandTitle: copyCommand,
            command: outcome.privilegedCommand,
            doneTitle: done
        )
    }

    // MARK: - The whole corpus

    /// Every line, in every outcome. A sentence a sweep cannot read is a
    /// sentence nothing is checking.
    static var everyLine: [String] {
        let endsAt = ProjectedEndTime(date: Date.now.addingTimeInterval(90 * 60))
        let refusals = [
            refusal(.commitmentActive(endsAt: endsAt)),
            refusal(.enforcementStateUnknown),
        ]
        let completions = [
            completion(for: UninstallOutcome(privilegedCommand: "sudo …")),
            completion(
                for: UninstallOutcome(
                    systemExtensionProblem: "macOS didn’t accept the request",
                    daemonProblem: "macOS didn’t accept the request",
                    collectionProblem: "the folder is in use",
                    privilegedCommand: "sudo …"
                )
            ),
        ]

        return [menuItem, settingsNote]
            + refusals.flatMap { [$0.title, $0.body, $0.acknowledgeTitle] }
            + [prompt.title, prompt.body, prompt.confirmTitle, prompt.cancelTitle]
            + completions.flatMap {
                [$0.title, $0.body, $0.copyCommandTitle, $0.doneTitle]
            }
    }
}
