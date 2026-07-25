# Menu bar extra & Settings

Ticket 0013 (issue #29). What the menu bar shows, why it lives where it lives,
and the checks that still need a human — ui-spec §12–§13, App Map decisions #2
and #6, `Wireframes - Hard States.dc.html` D2.

## One process, one truth

The menu bar extra is a `MenuBarExtra` scene in `RetreatApp`, beside the main
window — **not a second presentation process.**

The rule it exists to keep is ui-spec §2 principle 6: the window and the menu bar
must never disagree. The cheapest way to guarantee that is for there to be
nothing to disagree with. Both surfaces render the same `ActiveCommitmentModel`
instance — the single subscriber `DaemonSession` pushes every `DaemonStatus`
into — and the menu bar's whole content is `MenuBarPresentation.describing(...)`
over that one `EnforcementStatus`, with its headline, detail and Degraded
treatment taken from `EnforcementRibbon` and `DegradedPresentation`, the values
the window already uses. A second process would have meant a second XPC
subscription, a second countdown and two renderings that could drift apart
between pushes.

It costs nothing on the daemon side. Presence is *counted* per announced
connection (`docs/enforcement/lifecycle.md`), so one process is one
announcement, and a helper process could still be added later without a new
rule.

Two things follow from being in the same process:

- **The countdown belongs to the process, not to a window.** `RetreatApp.init()`
  calls `ActiveCommitmentModel.startCountdown()` beside `DaemonSession.start()`.
  A ticker owned by a window's `.task` would freeze when the last window closed,
  and the menu bar would re-render the same minute until the daemon's next push
  (~60 s).
- **The expiry beat closes itself.** `ActiveCommitmentModel` schedules the return
  to Idle when it adopts an expired status, rather than the status card doing it,
  because the menu bar can be the only surface on screen (App Map decision #7).

### The entry point is written out

`Retreat/Retreat/main.swift` replaces `@main`, and picks between `RetreatApp`
and a bare `TestHostApp` on `MenuBarVisibility.isTestHost`.

The unit tests are hosted by the app, and **declaring** a `MenuBarExtra` scene
sets up the status bar machinery — an `isInserted` of `false` does not prevent
it. On a machine without an interactive window session that never completes: CI
sat through the whole six-minute launch timeout and reported *"test runner never
began executing tests after launching"*, where a developer Mac passes. Bisected
on CI — removing the scene took the job from a 7-minute timeout to 1m52s green.

SwiftUI has no way to leave a scene out of a `some Scene` body (`SceneBuilder`
has no `buildOptional`; the compiler fails to even produce a diagnostic), so the
choice is made one level up, where it is a plain `if`.

Nothing is lost. Everything the menu bar decides lives in `MenuBarPresentation`
and `MenuBarRouting`, which are tested directly, and a test host that does not
run the shipping composition also does not open an XPC connection to the daemon
or hold a notification centre. `MenuBarPresentationTests.theseTestsRunInATestHost`
asserts the premise, so the detection cannot quietly stop working.

## The glyph

One enclosure — a rounded square — drawn in four fills (App Map decision #6):

| State | Fill |
|---|---|
| Setup incomplete | dashed outline |
| Idle | outline |
| Active | solid, with the remaining time beside it |
| Degraded | the same diagonal hatch the window's Degraded surfaces carry |

Expiry uses the Idle outline: nothing is running, and the *menu* carries the
brief reflection in words.

**The setup fill is a substitution and should be reviewed.** The App Map's matrix
asks for a setup state but the design files pick no drawing for it — the hi-fi
pass that was to compare candidate glyphs has not happened. A dashed outline is
the simplest candidate that follows the rule the other three follow: same
enclosure, different fill, legible without colour. `MenuBarGlyph.setup` is the
one line to change if the hi-fi pass lands elsewhere.

Every state is drawn as a **template image** — coverage only, no colour — so
AppKit tints it for the current appearance and inverts it while the item is
highlighted. That is what makes one drawing correct in light *and* dark.
`MenuBarGlyphTests` reads the real pixels back and asserts the design rule as an
ordering (solid > hatched > outline > dashed), a legible band of ink at 16, 18
and 22 pt, a centre that is solid / hollow / textured, and four distinct rasters.

## The entries

The wording is the Hard States D2 dropdown's, which for an active Commitment
lists exactly two rows — "Open Retreat" and "View status & strengthen" — over a
header carrying the state and the remaining duration. So the ticket's "status
summary, View status, Strengthen" is one header plus one entry here, not three
rows; the strengthen chooser it opens is ticket 0010's, with all three verbs.

`MenuBarIntent` is a closed list — `finishSetup`, `openRetreat`,
`startCommitment`, `viewStatusAndStrengthen`, `openSettings` — and the menu is
built from it and nothing else. There is no case that stops, pauses, shortens or
shrinks a Commitment, and no such request exists on the daemon's wire surface
either (ADR 0004, `DaemonOperation`).

ADR 0006's one-Commitment rule is kept in two independent places:

1. `MenuBarPresentation` does not *offer* a start while a Commitment is running —
   the entry becomes "View status & strengthen".
2. `MenuBarRouting.destination(of:in:)` re-reads the status when the entry is
   followed and sends every start to strengthening anyway, so a menu drawn a
   heartbeat before a Commitment began cannot start a second one.

Neither path can skip the four beats: `startCommitment` from Idle opens the full
activation flow (ui-spec §12 — no quick-activate).

## Settings

Three sections, and the view is built from `SettingsSection.allCases`, so a
fourth cannot appear without the enum growing a case: **Menu bar**, **Updates**,
**About**. No accounts, no payment, no sync (ADR 0012, 0019) — asserted as a
sweep over `SettingsCopy.everyLine`.

- **Launch at login** defaults off (story 65) and registers the app through
  `SMAppService.mainApp`. If macOS refuses — an unsigned development build, or a
  login item disallowed in System Settings — the switch goes back to what the
  system reports and says why, rather than sitting on while nothing is
  registered. Opening Settings re-checks: a login item removed in System
  Settings behind Retreat's back corrects the switch, while one still awaiting
  approval is left alone, because that is a choice the user did make. A login
  launch settles into the menu bar instead of putting the window in front of
  everything (`LoginLaunch`), unless the menu bar extra is hidden, in which case
  there would be nothing on screen at all.
- **Updates** is a preference and a sentence. The toggle reaches
  `AutomaticUpdateChecking`, which **ticket 0015 (issue #31) implements**; the
  protocol deliberately has no way to ask for an install, so nothing in Settings
  can become a path to replacing the daemon during a Commitment (ADR 0016).
- **About** is version, MIT License, and a link to the source (ADR 0019).

## Manual verification checklist

**Nothing below has been observed yet. This is the checklist, not a record.**
Every row is an expectation derived from the code and its automated tests.
Replace the Expected column with observations — dated — once someone has run it,
and attach the screenshots issue #29 asks for.

Cases 6–8 need the signed build and a real login item. `Scripts/release.sh`
(ticket 0016) produces that build; its own checklist is in
`docs/distribution.md`, and running it comes first.

| # | Case | Steps | Expected |
|---|---|---|---|
| 1 | Four states at 18 pt, light | Force each state (no daemon → setup; daemon idle → Idle; start a Commitment → Active; `dev-daemon.sh` into Degraded), screenshot the menu bar each time | Four visibly different marks; the hatch reads as texture, not as a smudge |
| 2 | Four states at 18 pt, dark | Repeat in Dark Mode, and again with the item click-highlighted | Same four marks, inverted by AppKit; nothing washes out |
| 3 | Live time, window closed | Start a Commitment, ⌘W the window, watch the menu bar for three minutes | The number beside the glyph counts down every minute; no window is open |
| 4 | Live time, app frontmost elsewhere | Same, with Retreat not the active app | Unchanged — the ticker belongs to the process |
| 5 | No second Commitment | With a Commitment running, open the menu | "View status & strengthen", no start entry; following it opens the strengthen chooser |
| 6 | Expiry beat | Let a short Commitment end with no window open | The menu briefly says the Commitment has ended, then returns to Idle on its own |
| 7 | Launch at login, on | Turn the switch on, log out and back in | Retreat is in the menu bar; **no** main window in front of the desktop |
| 8 | Launch at login, refused | Turn the switch on in an unsigned build | The switch returns to off and the sentence under it names the reason |
| 9 | Fresh preferences | Delete `~/Library/Application Support/Retreat/preferences.json`, open Settings | Launch at login is **off**; the menu bar extra is shown |
| 10 | Hiding the extra | Turn "Show Retreat in the menu bar" off during a Commitment | The item disappears; `dev-daemon.sh status` still reports the Commitment and `filterIsArmed: true` |
