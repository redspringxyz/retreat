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
        "Uninstalling removes all of what Retreat installed on this Mac. While a Commitment is "
        + "active, Retreat refuses to uninstall until it ends."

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
                    A Commitment is running, so Retreat keeps it going and won’t remove itself. \
                    You can uninstall once it ends \
                    (\(formatter.text(for: endsAt, asOf: now))). \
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
                    Retreat can’t confirm whether a Commitment is running right now. Nothing has \
                    been removed. Try again in a moment — a Commitment may still be in force.
                    """,
                acknowledgeTitle: refusalAcknowledge
            )
        }
    }

    // MARK: - The confirmation

    static let prompt = UninstallPrompt(
        title: "Uninstall Retreat?",
        body: """
            This removes what Retreat installed on this Mac and deletes your websites and \
            groups. No Commitment is running, so nothing is cut short. You’ll move Retreat to \
            the Trash at the end.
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
                "Website blocking is still installed — \($0). "
                    + "You can turn it off under Login Items & Extensions in System Settings."
            } ?? "Website blocking has been turned off."
        )

        if outcome.systemExtensionProblem != nil || outcome.daemonProblem != nil {
            if let problem = outcome.daemonProblem {
                lines.append("Background protection is still registered — \(problem).")
            }
            lines.append("Your websites and groups are still on this Mac. Try uninstalling again after resolving the issue.")
            return UninstallCompletion(
                title: "Retreat is partly uninstalled", body: lines.joined(separator: "\n\n"),
                copyCommandTitle: copyCommand, command: "", doneTitle: done
            )
        }
        lines.append("Background protection has been removed.")

        lines.append(
            outcome.collectionProblem.map {
                "Your websites and groups are still on this Mac — \($0)."
            } ?? "Your websites and groups have been deleted."
        )

        lines.append(
            """
            Retreat’s Commitment records are protected and need an administrator to remove. \
            Run this in Terminal to finish, then move Retreat to the Trash:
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
