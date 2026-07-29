# Updates, and why they wait

Ticket 0015 (issue #31). How Retreat updates itself without ever becoming a way
out of a Commitment — ADR 0016, ADR 0008, ADR 0011, ADR 0017, stories 86–87,
`Wireframes - Dialogs.dc.html` §5.

## The rule

An update may be **discovered, downloaded and staged** at any time. No
component — app, daemon, or system extension — may be **replaced** while a
Commitment is active (ADR 0016). The three ship together in one bundle
(0005/0016), so "install the update" and "replace the enforcement components"
are the same act, and the gate is on that act.

Deferring costs little: the v1 cap is 24 hours, so a staged update waits less
than a day. Installing early would cost an enforcement gap during exactly the
period Retreat exists to protect.

## The shape

```
Sparkle ──asks──▶ UpdateController ──asks──▶ UpdateInstallationGate
   ▲                     │                          ▲
   └── resume closure ◀──┘                    DaemonStatus (XPC, fetched now)
```

- `UpdateInstallationGate.ruling(for:)` is the whole rule, as a pure function of
  `DaemonStatus?`. Active Commitment → defer. Idle or expired → may install.
  **`nil` → defer**: a daemon that did not answer has not said there is no
  Commitment, and Retreat never installs into an enforcement state it cannot
  see.
- `UpdateController` is the only thing that can release an installation. It
  never *causes* one: the ability to replace components arrives as the updater's
  own resume closure, handed over when the updater asks whether it may proceed,
  and is invoked on the line after a fresh gate ruling. Between deferral and
  release the closure sits in one private property.
- `UpdateDriving` (the updater seam) and `AutomaticUpdateChecking` (the Settings
  seam, ticket 0013) both deliberately have **no install verb**, so neither the
  preferences surface nor the updater surface is a path to replacing the daemon
  mid-Commitment.
- The only method the updater calls on the Commitment authority is `status()`.
  It cannot activate, strengthen, extend, validate or announce — asserted in
  `UpdaterConfigurationTests.theUpdaterOnlyEverAsks`.

### The gate is asked twice

Once before the post-expiry confirmation goes on screen, and once after it comes
back, because a modal stays open for as long as a person takes to read it and a
Commitment can start in that time. There is no `await` between the second ruling
and the resume, so nothing can slip in behind it.

Status pushed over the daemon subscription is a **trigger, never an
authorization**: `UpdateController.apply(_:)` only decides whether to look, and
what it may do is settled by a status fetched for the occasion.

## Sparkle 2 is the choice, and is linked

Sparkle 2 is the implementation (ADR 0008: direct distribution means Retreat
owns its update path): the SPM package (pinned `2.x`), driven by
`SparkleUpdater` behind the `UpdateDriving` seam. Release builds compose it;
debug builds keep `NoUpdater`, because an unsigned build has neither the
`SUPublicEDKey` nor a Developer ID signature to verify a download against, and
an updater that checks a feed it can never accept an answer from is all
network use and no update path (`RetreatApp.makeUpdater()`).

| Seam | Sparkle |
|---|---|
| `setChecksAutomatically(_:)` | `SPUUpdater.automaticallyChecksForUpdates` — and the first write is what starts the updater, so the stored preference is in place before Sparkle's own first-launch permission prompt could ask a question Settings already answers |
| `installationDecider`, `.stagedSilently` | `SPUUpdaterDelegate.updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)` — the silent path. **Always taken over** (`true`): returning `false` even once would leave the next quit free to replace components between one gate ruling and the next. The handed-over block installs and relaunches *with no further UI*, so whatever the gate rules, nothing invokes it until a person has confirmed — the gate permitting only moves the offer up to now |
| `installationDecider`, `.userAccepted` | `updater(_:shouldPostponeRelaunchForUpdate:untilInvokingBlock:)` — the interactive path, where a person already accepted the install in Sparkle's UI. One fresh gate ruling stands between the click and the relaunch; permitted installs proceed without being asked twice |
| checks themselves | `updater(_:mayPerform:)` is left alone — blocking the *check* would defer discovery too, which ADR 0016 does not ask for |
| `UpdaterConfiguration.feedURL` | `SPUUpdaterDelegate.feedURLString(for:)` — answered from code, so the URL is stated once and held by `UpdaterConfigurationTests` rather than written by a build step |
| `UpdaterConfiguration.sendsSystemProfile` | `SPUUpdater.sendsSystemProfile` — **false** (ADR 0011) |
| `UpdaterConfiguration.automaticallyDownloadsUpdates` | `SPUUpdater.automaticallyDownloadsUpdates` — true, so an update stages during a Commitment |
| `UpdaterConfiguration.automaticallyInstallsUpdates` | Sparkle's install-on-quit — **false**: it would replace components without asking anyone. Held by the always-`true` take-over above, which is what removes the scheduled quit-time install |

**The origin distinction is load-bearing.** The wireframes' reading — "the
updater's own flow asks before it relaunches" — is true of Sparkle's
interactive path and false of its silent one: the silent path's only ask would
have been the quit itself, and its resume block relaunches without UI. So the
seam carries `UpdateOfferOrigin`, and an update staged silently with no
Commitment running is offered through the same confirm-install prompt the
post-expiry path uses (title, buttons and "Later" semantics identical; the
body drops "your Commitment ended" for an update that never waited one out).
The cost is stated in `SparkleUpdater`: while a held block waits — including
across a decline — Sparkle stalls its check cycle for the session, and a
declined update is raised again on the next launch.

## After the swap: the resync no component may skip

Sparkle replaces `Retreat.app` and relaunches it. That is one bundle on disk
but **three running components**, and the other two are still the old version
at the moment the new app starts:

- **The system extension** re-activates through the launch path that already
  exists: every launch sends `OSSystemExtensionRequest`
  (`SystemExtensionActivator.activateIfSupported()`), `sysextd` treats a
  same-team, same-identifier request as an upgrade and swaps the staged copy
  in `/Library/SystemExtensions` without a new approval prompt. Nothing new to
  build; the staged-update walkthrough below observes it.
- **The daemon** is the open half. launchd holds no `KeepAlive` for it — the
  job is `RunAtLoad` plus Mach-service activation — so the old binary keeps
  running until it exits, and nothing currently causes it to. The defined
  mechanism, deliberately daemon-side so no new verb joins the enumerated XPC
  surface (`DaemonOperation`): on its periodic beat the daemon compares the
  bundle version at its own `BundleProgram` path against the version it is
  running; on a mismatch **with no active Commitment** it exits cleanly, and
  the next XPC connection relaunches it as the new binary via Mach-service
  activation. The idle gate keeps ADR 0016's letter — a mid-Commitment
  version skew resolves itself at expiry, when the update could not have
  installed anyway. *Not implemented yet: it needs its own ticket, a test
  against the durable-state ladder (ADR 0018), and the walkthrough
  observation recorded here.* Until it lands, the honest statement is that
  after an update the daemon runs the old version until the next daemon exit
  (reboot, or launchd's own lifecycle), and the version-skew window is
  bounded by that.

### What adoption supplied, and what is still a human step

**Status:** the code half is done. The Sparkle 2 package is linked and
embedded; `SparkleUpdater` composes into release builds
(`RetreatApp.makeUpdater()`); `UpdaterConfiguration.feedURL` is the real feed
(`https://updates.retreat.redspring.xyz/appcast.xml`, provisioned — an R2
bucket behind the custom domain, see `docs/distribution.md` § "Update feed
hosting"); and `Scripts/release.sh` refuses to build a release without
`RETREAT_SPARKLE_PUBLIC_KEY`, writes `SUPublicEDKey` and
`SUEnableSystemProfiling = NO` into the built Info.plist, and signs Sparkle's
nested executables inside-out before the framework that seals them.
`Scripts/publish-appcast.sh` uploads the merged feed.

Still a human step, in order:

1. `Scripts/sparkle-keys.sh` on the release Mac — generate the EdDSA pair,
   export the encrypted backup, move it offline (§ "Key custody").
2. A release built with the public key exported, its DMG published as the
   GitHub release asset.
3. `Scripts/publish-appcast.sh` — the deliberate act that puts the release in
   front of every installed Retreat.
4. The staged-update walkthrough below, run against a *second* release,
   because autoupdate is only proven by an update actually arriving.

Step 1 happens once. Steps 2 and 3 — plus the version bump, the tests, the
tag and the GitHub release — are `Scripts/ship.sh` as one command, behind one
confirmation. Step 4 stays a walkthrough on a real Mac.

## Copy

`Wireframes - Dialogs.dc.html` §5, with **one clause changed**. The wireframe
says the update "will install automatically once the current one ends"; the
ticket's scope says "no auto-install mid-session surprise — user confirms". Both
cannot be printed, and Retreat asks, so the copy says Retreat asks:

> Retreat 1.2 is downloaded and staged. To keep your Commitment intact, it
> installs once the current one ends (~4:30 PM) — Retreat asks before it
> restarts.

The Settings note says the same thing beside the toggle it qualifies
(`SettingsCopy.updatesNote`, ui-spec §13): Retreat *offers* to install once the
Commitment ends.

Title, version, reason, End Time, the release-notes affordance and the single
"Got it" are the wireframe's. When the daemon cannot be reached the body names
no End Time, because Retreat does not have one — it must not promise something
about a Commitment nobody has confirmed exists (ui-spec §2 principle 2).

### A second dialog the wireframes do not have

Scope item 3 requires a confirmation after expiry ("no auto-install mid-session
surprise — user confirms"), and the wireframes have no such dialog because they
were drawn against the automatic-install reading. It is an `NSAlert` — "Install
Retreat 1.2?" / "Install and Restart" / "Later" — with "Later" as the default
button, since installing quits and relaunches an app someone may be using. Added
to ui-spec §10's dialog inventory; **design may want to draw it.** Declining
leaves the update staged and installable, and Retreat asks again the next time
the updater raises it.

## Checks that still need a human

None of these can run in CI: they need a signed build, a real feed, and a
machine with the daemon and system extension installed. They belong with ticket
0016's release checklist.

- [ ] A newer version in the appcast, offered while a Commitment is active:
      downloads, stages, shows §5's dialog, replaces nothing. Confirm the app,
      daemon and filter binaries are byte-identical before and after the
      Commitment's End Time is reached and the staged update has been offered.
- [ ] After expiry: the prompt appears, "Later" leaves the update staged and
      installable, "Install and Restart" replaces all three components and the
      app relaunches on the new version.
- [ ] Quit Retreat with an update staged during a Commitment, then reopen after
      expiry: the update is still staged and is offered, not silently installed.
- [ ] An update staged with *no* Commitment running: the install offer appears
      (the neutral body, no Commitment named), "Later" leaves it staged, and
      quitting installs nothing — the silent path's take-over is what holds
      Sparkle's install-on-quit off, and this is where that is observed.
- [ ] After an accepted install and relaunch: `systemextensionsctl list` shows
      the new extension version `[activated enabled]`, and record the running
      daemon's version against the bundle's — the skew and its window are the
      finding § "After the swap" needs.
- [ ] Network capture across a full check-download-install cycle: requests are
      limited to the appcast fetch and the release download. No profile query
      string, no ping, no third-party host (ADR 0011, ADR 0017).
- [ ] Block the feed host: enforcement is unaffected and no state changes
      (ADR 0017).
