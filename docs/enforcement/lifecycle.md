# UI ↔ daemon lifecycle

Ticket 0014 (issue #30). How the daemon learns that a Retreat user interface is
running, what quitting does, and what reopening reconstructs — the wiring behind
ADR 0013 and ADR 0014.

## The presence signal is an XPC connection, not a report

A presentation process announces itself **once**, over its own XPC connection:

```
announceUserInterface()  →  DaemonStatus
```

That is the entire vocabulary. There is no counterpart saying a user interface
has gone, because that fact is the connection ending — which the kernel observes
rather than the app cooperating in.

Three consequences, and they are the reason for the shape:

| | |
|---|---|
| **Quit, force-quit and crash are one event** | A process that dies cannot forget to file its departure, and a compromised one cannot claim to have left in order to get the filter disarmed. |
| **Announcing is opt-in** | A connection that never announces — `dev-daemon.sh status`, any future diagnostic — is not a presentation process and arms nothing. Connection lifetime *alone* would have made every reader of `status()` arm the filter. |
| **Presence is counted, not owned** | ADR 0014 says "while the Retreat UI is running", and Retreat ships two presentation processes. Either counts: presence rises with the first announcement and falls only after the last connection has gone. |

### The menu-bar interpretation

ADR 0014's "while the Retreat UI is running" is read as **any presentation
process**: the daemon holds a set of announced connections rather than a flag,
so presence rises with the first announcement and falls after the last
connection has gone.

**Ticket 0013 put the menu bar extra in the app, not in a helper process** — one
`MenuBarExtra` scene in `RetreatApp`, reading the same `ActiveCommitmentModel`
the window reads (`docs/design/menu-bar.md` records why). So there is one
process, one connection, one announcement, and this section describes a case
Retreat does not currently have.

The counted shape still earns its keep. It is what makes a second presentation
process a matter of adding one — a helper that opened at login without the app
would announce on its own connection and need no new rule — and it is why
`dev-daemon.sh status` arms nothing.

### The grace period

`UserInterfacePresence.departureGrace` (5 s) delays the **falling** edge only.
The rising edge is immediate, because the two mistakes are not symmetrical:
arming a moment early costs filter-path overhead on an idle Mac, and disarming a
moment early takes the filter down between an app quitting and the same app
relaunching. Five seconds covers a relaunch and a crash-and-reopen. (It would
also cover one presentation process handing over to another, if Retreat ever
had two — see above.)

### Why none of this can weaken a Commitment

`FilterArmingPolicy` arms on **any** of three independent conditions: an active
Commitment, a running user interface, an in-flight validation. Presence falling
to zero removes exactly one of them. Quitting during a Commitment therefore
changes nothing at all, and there is no XPC operation — not even a disabled one
— that could ask for more (`DaemonOperation`, `ProtocolSurfaceTests`).

## What the app does

`DaemonSession` runs for the life of the app scene and repeats three steps:

1. `announceUserInterface()` — arms the filter (story 53).
2. `validateEnforcement()` — ADR 0014's sentence is "opening Retreat arms *and*
   validates the filter".
3. `statusChanges()` — subscribe, and adopt every push.

The loop matters. The status stream *finishes* when the connection is lost, and
a window that merely re-subscribed would come back visible but **no longer
announced** — so the filter would disarm underneath it. Reconnecting is
announcing again.

The app persists no Commitment state of its own, so reopening reconstructs the
status display entirely from `status()` (ADR 0006's one consistent truth).

### When the daemon does not answer

`NSXPCConnection` has no call timeout, and a Mach service that launchd has
registered but whose daemon cannot spawn *accepts* messages: they queue, and
neither complete nor fail. Every path hung on that (issue #76) — onboarding's
test spun forever, and the privileged uninstaller could not reach the
durable-record fallback that exists for exactly this case.

So each request/reply call carries a deadline (`DaemonCallDeadlines`): five
seconds ordinarily, thirty for `validateEnforcement()` — whose own budget is two
five-second connection attempts inside a twenty-second probe-lending window — and
two in the uninstaller, which has a better-informed fallback than waiting. A
deadline raises `DaemonError.daemonDidNotAnswer`, which is *no answer* rather
than a verdict Retreat invented, and every surface treats it the way it treats an
unreachable daemon: the session waits and announces again, onboarding's test does
not pass and names the silence, activation is refused, and the uninstaller lets
the root-owned record decide — a record that itself refuses when it cannot be
read. Nothing here is a weakening path; ADR 0018's fail-open lives inside the
daemon and no client deadline reaches it.

Two things the deadline deliberately does **not** do. It does not invalidate the
connection: presence rides that connection, so tearing it down because one call
was slow would disarm the filter underneath a daemon that is alive and merely
busy. And it does not touch the pushes a subscription carries — it bounds the
subscribe request, not the long-lived stream that follows.

## Quitting

`QuitRetreat.ruling(for:cause:)` asks for the Dialogs-wireframe confirmation
**only** when the user chose Quit *and* the daemon has said a Commitment is
active. Everything else quits without ceremony:

- **Idle or expired** — nothing is running to misunderstand.
- **Nothing heard from the daemon** — the dialog's content is a promise about a
  running Commitment, and Retreat does not make promises about state it has not
  been told (ui-spec §2).
- **Logout, restart, shutdown** — story 59 asks that these simply preserve
  enforcement. A modal there would put Retreat in the way of the system's own
  lifecycle, and a quit dialog during logout can cancel the logout. The cause is
  read from the `kAEQuitReason` attribute of the `kAEQuitApplication` event
  AppKit is handling; anything not positively identified as a system quit is
  treated as a user quit, which is the direction that *shows* the confirmation.

The alert's key equivalents are set explicitly: Return keeps Retreat open, and
no keystroke quits — so neither a held Return nor a reflexive Escape dismisses
the sentence unread.

### A sheet must not answer for the quit policy

None of the above ran while a sheet was open. A SwiftUI `.sheet` is
window-modal, and AppKit gives a window in a modal session a veto over
`terminate:` — `NSWindow.preventsApplicationTerminationWhenModal` defaults to
`true` — so the quit Apple event was refused with `-128` and
`applicationShouldTerminate(_:)` was **never called** (issue #55, defect 8;
reproduced outside Retreat with a `Window` + `.sheet` probe). ⌘Q did nothing,
and because logout and shutdown deliver the same event, a Mac with any Retreat
sheet open would have silently cancelled its owner's logout — the very thing
story 59 is about.

So every sheet in the app is presented through `quittableSheet(…)`
(`Retreat/Lifecycle/QuittableSheet.swift`), which puts a zero-sized view inside
the sheet's content and clears the veto on its host window. All of them:
onboarding, the activation flow, strengthen, and the collection's
add-Website, delete-Group and delete-Website sheets. `.sheet(` appearing
anywhere outside that file is the tell that one was missed.

The ruling itself is untouched — clearing the veto changes only *who decides*,
and the decision lands back in `terminationReply()` → `QuitRetreat.ruling`, so
story 57's confirmation still appears when a Commitment is running, still runs
app-modal from inside `applicationShouldTerminate(_:)`, and logout still quits
in silence.

### Nor may a SwiftUI alert

A SwiftUI `.alert` is a sheet too, and it carried the same veto — issue #57,
reproduced on this Mac. With the collection's **New Group** prompt open,
`osascript -e 'quit app id "com.redspring.Retreat"'` came back `User canceled.
(-128)`, the process stayed, and `applicationShouldTerminate(_:)` was never
reached. On macOS 15 the prompt lands as an `_NSAlertPanel` with `isSheet ==
true` and `preventsApplicationTerminationWhenModal == true` — which is *not* the
default an `NSAlert` presented by hand arrives with, so SwiftUI's alert is the
thing that turns it on.

It could not be fixed the same way. `.alert`'s content builder takes buttons, so
there is nowhere inside an alert for the zero-sized view that a sheet carries;
the panel has to be found from outside. So the two naming prompts go through
`quittableAlert(…)` (`Retreat/Lifecycle/QuittableAlert.swift`), which puts that
zero-sized view in the *presenting* window instead and clears the veto on every
sheet that window takes. `.alert(` appearing anywhere outside that file is the
tell that a third prompt was added without it.

Two boundaries in that sentence are load-bearing:

- **The sheet's flag, not the parent's.** Which window AppKit reads was settled
  by experiment, not assumed: with a sheet up, clearing the flag on the parent
  changes nothing and clearing it on the sheet is what lets the quit through.
  The presenting window keeps its own default, and `QuittableAlertTests` pins
  that so a later tidy-up cannot put the veto back.
- **Sheets only.** The app-modal `NSAlert` dialogs — the quit confirmation, the
  uninstall dialogs, the update notices — are no window's sheet, so they never
  appear in that list. They go on blocking termination while they are up, which
  is exactly what an app-modal question is for.

## Manual verification checklist

**Almost nothing below has been observed yet. This is the checklist, not a
record.** The ticket's acceptance criterion asks for a recorded matrix on a dev
machine; every cell here is an *expectation* derived from the code and its
automated tests, and none of it has been run against a live daemon. Say so
wherever this table is cited, and replace the Expected column with observations —
dated, with the `dev-daemon.sh status` output — once someone has actually run it.

The one exception, and it is a narrow one: the `osascript` quit in case 13 has
been driven for real against the two naming prompts, before and after the issue
#57 fix, on a Debug build with no daemon installed. Nothing else in the table
has been run.

Automated coverage stops at the process boundary: `swift test` exercises the
real `NSXPCConnection` path over an anonymous listener, but not the privileged
Mach service, not `NEFilterManager`, and not actual reachability. Everything
below needs a dev machine, root, and — for the cases marked so — the signed
build.

**`SMAppService` registration needs the signed, un-sandboxed build (issue #21 /
ticket 0016).** Until that lands, use the development loop, which loads the same
executable and the same launchd job by hand:

```
./Scripts/dev-daemon.sh build
sudo ./Scripts/dev-daemon.sh load
./Scripts/dev-daemon.sh status     # readiness.filterConfigurationIsEnabled is the observable
```

| # | Case | Steps | Expected |
|---|---|---|---|
| 1 | Open → armed + validated | Launch Retreat, then `dev-daemon.sh status` | `readiness.filterConfigurationIsEnabled: true`, `readiness.validation: "passed"` with a fresh `validatedAt` |
| 2 | Idle quit → disarmed | ⌘Q with no Commitment, wait 5 s, `dev-daemon.sh status` | No confirmation appears; `readiness.filterConfigurationIsEnabled: false` |
| 3 | Idle quit → zero filter callbacks | After #2, exercise ordinary browsing | Zero provider callbacks (ticket 0005's counters); statistical equivalence to a clean pre-install machine is issues #10–#13's benchmark, not this checklist |
| 4 | Quit during a Commitment | Start a Commitment, ⌘Q | Dialog: "Quit Retreat?" / "Keep Open" / "Quit Retreat". "Keep Open" cancels |
| 5 | Quit during → enforcement continues | Confirm the quit, then `curl https://<a scoped domain>/` | Connection fails; `dev-daemon.sh status` still reports the Commitment and `filterConfigurationIsEnabled: true` |
| 6 | Reopen during → status restored | Relaunch Retreat | Status card shows the same Scope, remaining duration and End Time, reconstructed from `status()` alone |
| 7 | Force-quit during | `kill -9` the Retreat app during a Commitment | `curl` to a scoped domain still fails; `filterConfigurationIsEnabled: true` throughout |
| 8 | Force-quit while idle | `kill -9` with no Commitment, wait 5 s | `filterConfigurationIsEnabled: false` |
| 9 | Relaunch inside the grace period | Quit and relaunch within 5 s while idle | `filterConfigurationIsEnabled` never reads `false` |
| 10 | Daemon restart under a live app | `sudo launchctl kickstart -k system/com.redspring.Retreat.daemon` | Within a few seconds the app's status returns, and `filterConfigurationIsEnabled: true` again — the session re-announced |
| 11 | Logout / restart during | Log out and back in, or restart, during a Commitment | **No dialog** — Retreat must not stand in the way of the system's own lifecycle (story 59). Commitment intact, `curl` to a scoped domain still fails |
| 12 | Deleting the app bundle during | Move `Retreat.app` to the Trash during a Commitment | Enforcement continues (story 60) |
| 13 | Quit with a sheet or a naming prompt open, idle | With no Commitment, open each in turn — onboarding, the activation flow, strengthen, add-Website, delete-Group, delete-Website, **New Group**, **Rename Group** — and quit from each with ⌘Q, the Quit menu item, and `osascript -e 'quit app id "com.redspring.Retreat"'` | Retreat quits without ceremony from every one of them; the `osascript` exits 0 and the process is gone. Before the fix this failed with `User canceled. (-128)` — for the six sheets (issue #55) and for the two naming prompts (issue #57). The `osascript` half has been observed for **New Group** and **Rename Group**, both directions, on a Debug build; ⌘Q, the menu item, and the six sheets have not |
| 14 | Quit with a sheet or a naming prompt open, during a Commitment | Start a Commitment, open a sheet or a naming prompt, ⌘Q | The story 57 confirmation appears *over* it and behaves: "Keep Open" cancels, "Quit Retreat" quits and enforcement continues |
| 15 | Logout with a sheet or a naming prompt open | Open a sheet or a naming prompt, then log out | The logout completes — **no dialog, no cancelled logout** (story 59). Log back in, `dev-daemon.sh status`: any Commitment intact |

Cases 11 and 12 depend on the daemon being installed the supported way, so they
are only meaningful once the signed build exists; run them then.

`Scripts/release.sh` (ticket 0016) is what produces that build, and case 12 —
deleting the app bundle during a Commitment — has a documented expectation
waiting for it in `docs/distribution.md` § "Deleting the app bundle during a
Commitment": enforcement continues, and the daemon cannot be relaunched, which
is a finding for issue #1 rather than a pass or a fail here.
