# Updates and maintenance

Release builds use Sparkle. Debug builds and UI fixtures use `NoUpdater`.
The automatic-check preference controls discovery. The app disables automatic
downloads and sets `SUAllowsAutomaticUpdates` to false in the built Info.plist.
The archive script checks that key before signing. Sparkle verifies releases
against the EdDSA public key supplied by the release pipeline.

## From discovery to relaunch

1. `UpdateController` starts with offers disabled. A current, compatible idle
   or expired status allows a Sparkle offer. A running Commitment or a lost
   connection closes that gate. An update check can still fetch the feed.
2. Sparkle calls `updater:shouldProceedWithUpdate:updateCheck:error:` before
   offering a release. After acceptance the delegate postpones relaunch
   using `updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:`.
   The hosted tests check these Objective-C selectors on the production type.
3. A fresh daemon status determines whether to defer. The daemon must also
   grant a 120-second exclusive reservation before the app invokes the
   relaunch callback. Granting a reservation checks durable state, rejects
   active Commitments and excludes other maintenance and new activation.
   A deferred offer waits for an idle status and confirmation. The app asks
   for the reservation after that prompt closes.
4. On abort the app releases the reservation. On relaunch a different build
   can finish the saved reservation after its matching daemon answers.
   If that fails, the lease expires on the daemon's continuous clock.
   A lease bounds ordinary handoff time. It cannot cover an arbitrarily
   delayed installer or stop an administrator replacing files independently.

A previous build may already have staged a silent installation. The legacy
callback can offer immediate installation after confirmation. Returning true
does **not** veto Sparkle's own install attempt at quit. Treat this as a
separate upgrade case. See Sparkle's [delegate contract](https://sparkle-project.org/documentation/api-reference/Protocols/SPUUpdaterDelegate.html)
and [configuration keys](https://sparkle-project.org/documentation/customization/).

## Component versions after replacement

Replacing the app bundle does not establish which daemon or extension is
running. The app inspects extension properties, checks protocol compatibility
and shows recovery guidance on mismatches. It avoids automatic unregister
on connection failure. An old daemon may still require a restart. A pending
system extension replacement can also require a restart. Confirm the selected
build and rerun the diagnostic before relying on a new installation.

## Signed upgrade checks

Use a disposable Mac with two signed builds and a dedicated test feed.
Follow [distribution instructions](../distribution.md) for signing and key custody.

- Exercise automatic discovery, manual checks, a previous silent download,
  Later, immediate quit, installer cancellation and relaunch.
- Repeat with an active Commitment and a lost daemon. Start a Commitment
  while a prompt is open. Verify no new activation during a granted lease,
  including from another login session, and recovery after an interrupted update.
- Compare app, daemon and enabled extension builds before and after the swap.
  Verify the collection, approvals, provider path and expiry on the new build.
- Check that an unavailable feed leaves enforcement intact. Run
  `bash Scripts/tests/appcast.sh` locally to exercise publication against fakes.
  The publisher accepts an absent feed only on HTTP 404 with explicit
  `--initialize`. It checks history and rechecks the feed before upload.
  Serialize publishers because the final remote write is not conditional.
