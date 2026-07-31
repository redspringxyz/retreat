import Foundation
import RetreatAuthority
import RetreatCore
import RetreatIPC

// The root launch daemon: the sole local authority for Commitment state
// (ADR 0013, 0017). It runs outside any login session, so quitting the UI,
// logging out, or restarting cannot weaken an active Commitment.
//
// Everything worth testing lives in the RetreatAuthority and RetreatIPC package
// targets, exercised by `swift test`. This entry point only decides how the
// daemon runs.

/// In development the daemon is loaded by `Scripts/dev-daemon.sh` from an
/// unsigned build, where no Developer ID signature exists to pin. Production
/// builds demand Retreat's own signature from every client.
///
/// The requirement itself is provisional; see ``CodeSigningRequirement`` and
/// issue #8.
#if DEBUG
    let clientRequirement: CodeSigningRequirement? = nil
#else
    let clientRequirement: CodeSigningRequirement? = .official
#endif

/// Reports the daemon's status over XPC and exits — the development loop's
/// `dev-daemon.sh status` uses it to prove the Mach service answers.
///
/// Read-only by construction: the only thing this mode can ask for is
/// `status()`, so a diagnostic affordance can never become a way to weaken a
/// Commitment.
func reportStatusThenExit() -> Never {
    final class Outcome: @unchecked Sendable {
        var code: Int32 = 0
    }

    let outcome = Outcome()
    let finished = DispatchSemaphore(value: 0)
    let client = XPCCommitmentAuthorityClient(codeSigningRequirement: clientRequirement)

    Task {
        defer { finished.signal() }
        do {
            let status = try await client.status()
            let json = try JSONEncoder().encode(status)
            print(String(decoding: json, as: UTF8.self))
        } catch {
            FileHandle.standardError.write(
                Data("Could not reach the Retreat daemon: \(error)\n".utf8)
            )
            outcome.code = 1
        }
    }

    finished.wait()
    exit(outcome.code)
}

/// Runs the end-to-end enforcement validation against the live daemon and
/// prints the resulting readiness — the development loop's
/// `dev-daemon.sh validate`, and the transcript the manual checklist in
/// `docs/enforcement/validation.md` asks for.
///
/// Read-only in the sense that matters: the check lends the provider a
/// temporary validation probe for a controlled domain and takes it away again.
/// It cannot touch a Commitment's Scope, and its only effect on the daemon is
/// to make it *more* or *less* willing to accept an activation — never to
/// start, weaken, or end one.
func validateEnforcementThenExit() -> Never {
    final class Outcome: @unchecked Sendable {
        var code: Int32 = 0
    }

    let outcome = Outcome()
    let finished = DispatchSemaphore(value: 0)
    let client = XPCCommitmentAuthorityClient(codeSigningRequirement: clientRequirement)

    Task {
        defer { finished.signal() }
        do {
            let status = try await client.validateEnforcement()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(status.readiness), as: UTF8.self))
            // A failed check is a successful run that reports a failure, and
            // the exit status says so, so a checklist step can be scripted.
            outcome.code = status.readiness.validation == .passed ? 0 : 2
        } catch {
            FileHandle.standardError.write(
                Data("Could not reach the Retreat daemon: \(error)\n".utf8)
            )
            outcome.code = 1
        }
    }

    finished.wait()
    exit(outcome.code)
}

/// The privileged half of the supported uninstall (ADR 0001, story 61) —
/// `Scripts/uninstall.sh`, and the command the in-app uninstall hands over.
///
/// **This is where the refusal is enforced.** The in-app flow refuses too, but
/// a refusal a person can walk around by not opening the app is not a refusal.
/// Here the answer comes from the running authority over XPC and, when the
/// daemon is not running, from the root-owned durable record it left behind —
/// so stopping the daemon first is not a way to get permission.
///
/// Exit codes: `0` removed, `3` refused, `4` permitted but something is still
/// there, `77` not run as root.
func uninstallThenExit() -> Never {
    guard geteuid() == 0 else {
        FileHandle.standardError.write(
            Data("Retreat's uninstaller needs root — re-run it with sudo.\n".utf8)
        )
        exit(77)
    }

    // Deliberately impatient (``DaemonCallDeadlines/uninstaller``, two seconds).
    // This mode has a better-informed fallback than waiting — the root-owned
    // record on disk — so a daemon that is not answering costs a moment here
    // rather than the terminal session it cost in issue #76, where a service
    // that launchd had registered but could not spawn queued this call forever.
    let client = XPCCommitmentAuthorityClient(
        codeSigningRequirement: clientRequirement,
        deadlines: .uninstaller
    )

    // Unlike the two diagnostics above, this mode cannot park the main thread
    // on a semaphore: `NEFilterManager` delivers its completions on the main
    // queue, so a blocked main thread would wait for a reply that can only
    // arrive once main is free — a deadlock, and the same one the daemon's
    // start-up ordering below is careful to avoid. `dispatchMain()` keeps the
    // main queue serviced instead, and the exit happens inside the task.
    Task {
        // The live daemon first: it is the authority, and it knows about a
        // Commitment that started a moment ago. Only when it does not answer
        // does the record on disk decide — and an unreadable record refuses.
        //
        // "Does not answer" now includes the silence issue #76 found: the call
        // ends in ``DaemonError/daemonDidNotAnswer(afterSeconds:)`` when the
        // deadline passes, which `try?` reads as no status, exactly as it reads
        // a daemon that was never there. No answer is not permission — the
        // record still has to say so, and it refuses when it cannot be read.
        let ruling: UninstallRuling
        if let status = try? await client.status() {
            ruling = UninstallGate.ruling(for: status)
        } else {
            ruling = PrivilegedUninstall.rulingFromDurableState()
        }

        let report = PrivilegedUninstall().perform(given: ruling)

        switch report.refusal {
        case .commitmentActive(let endsAt):
            let formatted = endsAt.date.formatted(date: .abbreviated, time: .shortened)
            print(
                """
                Retreat can’t be uninstalled while a Commitment is active. Nothing has been \
                removed. Removal becomes available when the Commitment ends — projected \
                ~\(formatted). Time while this Mac is shut down doesn’t count, so that can \
                move later.
                """
            )
        case .enforcementStateUnknown:
            print(
                """
                Retreat can’t tell whether a Commitment is active, so it has removed nothing. \
                Start Retreat, let it reach the daemon, and try again.
                """
            )
        case nil:
            // Best effort, and said out loud either way: removing the filter
            // configuration needs the Network Extension entitlement, which a
            // root process signed without it is refused for — observed
            // 2026-07-26 as a permission denied here (issue #73). Since issue
            // #82 the daemon ships inside an app-like wrapper carrying a
            // provisioning profile that authorizes the entitlement; whether that
            // makes this call succeed is the maintainer's observation to record.
            // See docs/distribution.md § "The daemon's restricted entitlement".
            do {
                try await NEFilterManagerConfiguration().removeFromPreferences()
                print("Removed Retreat’s content filter configuration.")
            } catch {
                print(
                    """
                    Could not remove the content filter configuration (\(error.localizedDescription)). \
                    If System Settings ▸ Network ▸ Filters still lists Retreat, remove it there.
                    """
                )
            }

            for step in report.steps {
                switch step.outcome {
                case .removed: print("Removed \(step.item)")
                case .notPresent: print("Not present: \(step.item)")
                case .failed(let reason): print("Still there: \(step.item) — \(reason)")
                }
            }
            print(
                report.isComplete
                    ? "Retreat’s privileged components are off this Mac. Move Retreat.app to the Trash to finish."
                    : "Some pieces are still here; see above."
            )
        }

        exit(report.exitCode)
    }

    dispatchMain()
}

if CommandLine.arguments.dropFirst().contains("--report-status") {
    reportStatusThenExit()
}

if CommandLine.arguments.dropFirst().contains("--uninstall") {
    uninstallThenExit()
}

if CommandLine.arguments.dropFirst().contains("--validate") {
    validateEnforcementThenExit()
}

// State survives daemon restarts through two root-owned durable records: the
// current one and the last-known-good copy behind it. Constructing the authority
// walks ADR 0018's ladder — current, then last-known-good, then fail open — so
// by the time this line returns the daemon is holding the strongest Commitment
// state it could recover. Anti-rollback remains open in issue #8.
let authority = CommitmentAuthority(durableState: .file())

// The content filter's controller (ADR 0014, ticket 0005). It publishes the
// Scope the provider enforces and arms the filter configuration while a
// Commitment is active or a Retreat user interface is running. Both halves are
// live: the UI half arrives through `UserInterfacePresence` below.
//
// Constructed before the health coordinator because the daemon's parts form a
// ring: health verifies through ticket 0007's validator, which borrows its
// ephemeral validation probe from this coordinator. The fault reporter is wired
// back below.
let filterCoordinator = FilterArmingCoordinator(
    authority: authority,
    configuration: NEFilterManagerConfiguration()
)

// The end-to-end enforcement validation (ADR 0014, ticket 0007): it lends the
// provider a temporary validation probe for a controlled domain, tries to reach
// it through the ordinary network stack, then tries the sibling never lent, so
// "the filter dropped it" is never confused with "the network is down". The same
// component answers all three questions the product asks — onboarding's test,
// the pre-activation check, and ADR 0018's revalidation after a path change.
let validator = EnforcementValidator(
    lender: filterCoordinator,
    path: filterCoordinator,
    connector: URLSessionDiagnosticConnector(),
    recorder: authority
)

// Enforcement health (ADR 0018): the Degraded machine, the recovery retries, and
// network-path revalidation. `restoreEnforcement()` settles what the daemon may
// claim about the state it just recovered. Its verifier is the validator above,
// so a Degraded Commitment returns to healthy only on evidence that the real
// path still drops what it is told to drop (story 73).
//
// `onHealthEvent:` is deliberately left at its default. The event it emits —
// exactly one per healthy⇄Degraded crossing — is the right *shape* for ADR
// 0018's single notification, but this process cannot deliver one: it is a root
// launchd daemon with no login session and no application bundle, and
// `UNUserNotificationCenter` requires both. So the notification is raised app
// side, off the health verdict that already rides `DaemonStatus`, and ticket
// 0011's `NotificationEdges` reproduces the once-per-crossing rule there. See
// `UserNotificationPoster` for the full note, including what that costs.
let health = EnforcementHealthCoordinator(authority: authority, verifier: validator)

// Wired back the other way too, so a durable write that fails while a Commitment
// is running — or a filter configuration that will not arm — becomes a Degraded
// status with recovery retrying, rather than a record that quietly stopped being
// written.
Task {
    await authority.setFaultReporter(health)
    await filterCoordinator.setFaultReporter(health)
}

// The daemon's clock, and the only thing that consumes a Commitment's remaining
// duration (ADR 0015). Its defaults are the production choices: the sleep-aware
// `mach_continuous_time()` counter, the real wall clock — used only to render the
// projected End Time — and the macOS clock/time-zone notifications. A restarted
// daemon resumes from the durable checkpoint above, never from a wall-clock
// delta, so a favourable clock change cannot advance expiry (story 45).
//
// Started on a Task because the metronome is actor-isolated; there is no matching
// `stop()` here on purpose — the daemon measures for as long as it exists, and
// stopping the clock is not a way to end a Commitment.
let commitmentClock = CommitmentClock(authority: authority)
Task { await commitmentClock.start() }

// Restore enforcement *before* the Mach service starts answering. The
// acceptance criterion is an ordering one — a restart must not report a healthy
// Commitment before its Scope is back in force — and ordering is easiest to get
// right when it is written down as ordering. Only the two cheap, local steps are
// waited on: recovering the record and publishing the Scope. Arming the filter
// configuration is not, because `NEFilterManager` completes on the main queue,
// and blocking main until it finished would be a deadlock rather than a
// guarantee; the daemon's own status stays honest in the meantime, since health
// only reaches healthy once restoration has settled.
//
// The wait is bounded. A root daemon that never answers XPC is worse than one
// that answers a moment early: the status it would give is truthful either way,
// because the authority reports Degraded for any state it has not put back in
// force, so the deadline costs honesty nothing and buys a daemon that always
// comes up.
let enforcementRestored = DispatchSemaphore(value: 0)
Task {
    await filterCoordinator.publishCurrentScope()
    await health.restoreEnforcement()
    await health.start()
    enforcementRestored.signal()
    // Arming happens after the wait is released, never inside it.
    await filterCoordinator.start()
}
_ = enforcementRestored.wait(timeout: .now() + .seconds(10))

// How the daemon knows a Retreat presentation process is running (ADR 0014,
// ticket 0014). A main window or menu bar announces itself once on its XPC
// connection and stays present for that connection's lifetime, so quitting,
// force-quitting and crashing are the same event and none of them needs the
// app's cooperation to be noticed. The falling edge waits out a short grace
// period so a relaunch does not make the filter configuration flap.
//
// Constructed here rather than inside the service because the reporting edge
// belongs to the filter coordinator, and this file is where the daemon's parts
// are wired to each other.
let userInterfacePresence = UserInterfacePresence(reporting: filterCoordinator)

let service = DaemonXPCService(
    authority: authority,
    codeSigningRequirement: clientRequirement,
    validator: validator,
    userInterfacePresence: userInterfacePresence,
    // The onboarding nudge: the app observes the system-extension approval
    // land and asks for arming right then, so the first save — and macOS's
    // filter-content consent alert with it — happens under step 2's checklist
    // rather than inside the enforcement test.
    filterArming: filterCoordinator
)
service.listenForever()
