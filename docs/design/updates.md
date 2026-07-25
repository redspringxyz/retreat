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

## Sparkle 2 is the choice, and is not linked yet

Sparkle 2 is the intended implementation (ADR 0008: direct distribution means
Retreat owns its update path). `UpdateDriving` is shaped to its API:

| Seam | Sparkle |
|---|---|
| `setChecksAutomatically(_:)` | `SPUUpdater.automaticallyChecksForUpdates` |
| `installationDecider` / the resume closure | `SPUUpdaterDelegate.updater(_:shouldPostponeRelaunchForUpdate:untilInvoking:)` — postpone, hold the invocation, invoke it when the Commitment ends |
| `UpdaterConfiguration.feedURL` | `SPUUpdater.feedURL` |
| `UpdaterConfiguration.sendsSystemProfile` | `SPUUpdater.sendsSystemProfile` — **false** (ADR 0011) |
| `UpdaterConfiguration.automaticallyDownloadsUpdates` | `SPUUpdater.automaticallyDownloadsUpdates` — true, so an update stages during a Commitment |
| `UpdaterConfiguration.automaticallyInstallsUpdates` | Sparkle's install-on-quit — **false**: it would replace components without asking anyone |

**The framework is not linked in this ticket.** It needs a Developer ID-signed
build, an EdDSA-signed appcast and somewhere to host it — all ticket 0016
(issue #32) — and an unsigned development build could not verify a downloaded
update if it fetched one. Linking it now would add a binary dependency no test
could exercise and a feed no build could verify, so the shipping app is wired to
`NoUpdater`: it accepts the preference and looks for nothing. Everything around
it is real and tested, so adoption is a change to one composition line in
`RetreatApp.init()`.

### What ticket 0016 has to supply

1. The Sparkle 2 package, embedded and signed with the app.
2. A hosted appcast, and the real feed URL replacing
   `UpdaterConfiguration.placeholderFeedURL` (drop `feedIsPlaceholder`).
3. The EdDSA key pair: `SUPublicEDKey` in the app's Info.plist, private key kept
   out of the repo.
4. The Info.plist keys that mirror `UpdaterConfiguration` for the values Sparkle
   reads before any code runs — at minimum `SUEnableSystemProfiling = NO`.
5. Replacing `NoUpdater()` in `RetreatApp.init()` with the Sparkle driver, and
   setting `installationDecider` on it.

## Copy

`Wireframes - Dialogs.dc.html` §5, with **one clause changed**. The wireframe
says the update "will install automatically once the current one ends"; the
ticket's scope says "no auto-install mid-session surprise — user confirms". Both
cannot be printed, and Retreat asks, so the copy says Retreat asks:

> Retreat 1.2 is downloaded and staged. To keep your Commitment intact, it
> installs once the current one ends (~4:30 PM) — Retreat asks before it
> restarts.

Title, version, reason, End Time, the release-notes affordance and the single
"Got it" are the wireframe's. When the daemon cannot be reached the body names
no End Time, because Retreat does not have one — it must not promise something
about a Commitment nobody has confirmed exists (ui-spec §2 principle 2).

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
- [ ] Network capture across a full check-download-install cycle: requests are
      limited to the appcast fetch and the release download. No profile query
      string, no ping, no third-party host (ADR 0011, ADR 0017).
- [ ] Block the feed host: enforcement is unaffected and no state changes
      (ADR 0017).
