import Foundation
import RetreatAuthority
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

if CommandLine.arguments.dropFirst().contains("--report-status") {
    reportStatusThenExit()
}

// State survives daemon restarts through two root-owned durable records: the
// current one and the last-known-good copy behind it. Constructing the authority
// walks ADR 0018's ladder — current, then last-known-good, then fail open — so
// by the time this line returns the daemon is holding the strongest Commitment
// state it could recover. Anti-rollback remains open in issue #8.
let authority = CommitmentAuthority(durableState: .file())

// Enforcement health (ADR 0018): the Degraded machine, the recovery retries, and
// network-path revalidation. `restoreEnforcement()` settles what the daemon may
// claim about the state it just recovered.
let health = EnforcementHealthCoordinator(authority: authority)

// Wired back the other way too, so a durable write that fails while a Commitment
// is running becomes a Degraded status with recovery retrying, rather than a
// record that quietly stopped being written.
Task { await authority.setFaultReporter(health) }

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

// The content filter's controller (ADR 0014, ticket 0005). It publishes the
// Scope the provider enforces and arms the filter configuration while a
// Commitment is active or a Retreat user interface is running. The UI half of
// that condition is not wired yet — how the daemon learns a presentation
// process is running is ticket 0014's — so today only an active Commitment
// arms the filter, which is the safe half.
//
// Started on a Task, like the clock above: `NEFilterManager` delivers its
// completions on the main queue, so blocking main until arming finished would
// be a deadlock, not a guarantee.
let filterCoordinator = FilterArmingCoordinator(
    authority: authority,
    configuration: NEFilterManagerConfiguration(),
    faults: health
)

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

let service = DaemonXPCService(authority: authority, codeSigningRequirement: clientRequirement)
service.listenForever()
