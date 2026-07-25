# Signing, notarization, installing and uninstalling

Ticket 0016 (issue #32). How an official Retreat build is signed, notarized and
delivered (ADR 0008), and how it is taken off a Mac again — including the
refusal that makes uninstall not an everyday bypass (ADR 0001, story 61).

Everything here that a machine can check is checked by `DistributionTests`.
Everything else needs a certificate, an Apple account or a physical Mac, and is
on the checklists at the end. Nothing on those checklists has been run yet: this
document is what makes them runnable.

## Components and identifiers

| Component | Bundle identifier | Where it lives in the bundle |
|---|---|---|
| `Retreat.app` | `com.redspring.Retreat` | the bundle itself |
| `RetreatFilter.systemextension` | `com.redspring.Retreat.filter` | `Contents/Library/SystemExtensions/` |
| `RetreatDaemon` | `com.redspring.Retreat.daemon` | `Contents/MacOS/RetreatDaemon` |
| launchd job | `com.redspring.Retreat.daemon` | `Contents/Library/LaunchDaemons/com.redspring.Retreat.daemon.plist` |

Team ID **TJ3XUYKKCF** (Redspring Software, LLC). The daemon's Mach service is
`com.redspring.Retreat.daemon`; the launchd label is the same string, and
`SMAppService.daemon(plistName:)` finds the job by the property list's file
name. `RetreatDaemonService` in `RetreatIPC` is the single source of all three,
and `DistributionTests` fails if the project stops agreeing with it.

Deployment target macOS 15 (ADR 0009). Universal by default — the Release
configuration builds for whatever `ONLY_ACTIVE_ARCH` leaves on, which for an
archive is both architectures. Issue #15's last testing decision stands: current
physical-Mac evidence is Apple silicon only, and release readiness has to add
Intel coverage or amend ADR 0009 rather than narrow the requirement quietly.

## Entitlements

| Target | Entitlement | Development value | Developer ID value |
|---|---|---|---|
| `Retreat` | `com.apple.developer.system-extension.install` | `true` | `true` |
| `RetreatFilter` | `com.apple.developer.networking.networkextension` | `content-filter-provider` | `content-filter-provider-systemextension` |
| `RetreatDaemon` | `com.apple.developer.networking.networkextension` | `content-filter-provider` | `content-filter-provider-systemextension` — **open question, see below** |

Two directories, and the difference between them is exactly the suffix:

- `Retreat/Entitlements/` — development signing. What Xcode uses for the
  `xcodebuild` builds, the dev loop, and CI (which signs nothing at all).
- `Retreat/Entitlements/DeveloperID/` — what `Scripts/release.sh` applies when
  it re-signs the archive.

A Network Extension shipped as a **system extension** under Developer ID must
carry the `-systemextension`-suffixed value; the plain value is for development
and App Store signing, and the Developer ID provisioning profiles carry the
suffixed one. The two must agree or the extension will not activate (Apple DTS,
[forum thread 737894](https://developer.apple.com/forums/thread/737894)).

**No Apple approval is needed.** The Network Extension request form covers
`NEHotspotHelper`-class APIs. Content filters have been generally available for
Developer ID distribution since macOS 10.15. The capability is enabled on both
App IDs and both provisioning profiles exist — see `Signing/README.md`.

### The app sandbox is off, and that is this ticket's decision

`ENABLE_APP_SANDBOX = NO` on the app target, decided here (with 0012) after
tickets 0003 and 0005 deliberately left it alone.

A sandboxed app can neither install a system extension nor register a launch
daemon with `SMAppService`, which is the whole of Retreat's privileged setup. A
Mac App Store build would have to solve this differently; ADR 0008 says Retreat
is not one. Two settings Xcode adds beside the sandbox went with it —
`ENABLE_USER_SELECTED_FILES` and `REGISTER_APP_GROUPS` — because both grant
entitlements that mean nothing outside the sandbox, and an entitlement nothing
enforces invites the belief that something does.

**There are no app groups.** Ticket 0016's scope named "app groups for the 0005
Scope seam", and 0005 chose otherwise for a stated reason: the daemon and the
provider both run as root, and the Scope travels as a root-owned file at
`/Library/Application Support/Retreat/enforcement-directive.json` rather than
through an app-group container, because re-saving a provider configuration
reloads the filter and disturbs unrelated traffic. So there is no
`com.apple.security.application-groups` value to sign, and `DistributionTests`
asserts that none appears.

### The daemon's restricted entitlement

`RetreatDaemon` is a bare Mach-O executable. Only *bundles* embed provisioning
profiles, so nothing on the Mac vouches for the restricted Network Extension
entitlement it is signed with. This is the question ticket 0016 was told to
settle empirically, and it cannot be settled from CI. Three candidate answers,
in the order worth trying:

1. **The daemon may not need it.** `NEFilterManager` configuration from a root
   process may be permitted on the strength of being root. If so, sign the
   daemon with `DeveloperID/RetreatDaemon-NoNetworkExtension.entitlements` and
   the question disappears — this is the outcome to hope for, and the reason
   that empty file exists.
2. **It may be honoured anyway**, because the daemon is signed by the same team
   as the app whose profile authorizes the capability. Plausible, undocumented,
   and therefore not something to ship on without seeing it work.
3. **Repackage.** If neither holds, the daemon becomes a nested bundle —
   `Contents/Library/Helpers/RetreatDaemon.app` — which *can* embed a profile,
   and the launchd property list's `BundleProgram` points at the executable
   inside it. `SMAppService` accepts any relative path inside the app bundle, so
   this is a build-phase and plist change, not a redesign.

**The experiment is one environment variable**, so it can be run in either
order without a code change:

```
RETREAT_DAEMON_NETWORK_EXTENSION=1 ./Scripts/release.sh --skip-notarize   # default
RETREAT_DAEMON_NETWORK_EXTENSION=0 ./Scripts/release.sh --skip-notarize   # candidate 1
```

Install each build and watch whether the daemon can arm the filter:
`./Scripts/dev-daemon.sh status` reports `readiness.filterIsArmed`, and the
daemon logs an arming fault when `NEFilterManager` refuses. Record which
combination worked, here, in this section.

## The release pipeline

```
Scripts/release.sh
  preflight ─▶ archive ─▶ embed profiles ─▶ sign inside-out ─▶ verify
            ─▶ DMG ─▶ notarytool ─▶ staple ─▶ spctl + stapler validate
            ─▶ Scripts/appcast-entry.sh
```

**Why not Xcode's Organizer.** With Xcode 26 and earlier, Direct Distribution
cannot export an app containing a Network Extension system extension. Apple's
documented workaround is to archive, swap in the Developer ID profiles and the
suffixed entitlements, and re-sign every nested component from the inside out —
which is what the script does, in that order, because signing a bundle seals
what is inside it and re-signing a component afterwards invalidates its
container.

What the script refuses to guess at, and names when it is missing:

- a `Developer ID Application: … (TJ3XUYKKCF)` identity in the login keychain;
- `Signing/Retreat_App_Developer_ID.provisionprofile` and
  `Signing/Retreat_Filter_Developer_ID.provisionprofile` (gitignored — download
  them again on a fresh machine);
- a `notarytool` keychain profile (default name `retreat-notary`).

`./Scripts/release.sh --check` runs the preflight alone and builds nothing.
`--skip-notarize` signs and packages without submitting, for a dry run; it says
loudly that the result must not ship.

**CI signs nothing.** The CI command keeps `CODE_SIGNING_ALLOWED=NO
CODE_SIGN_IDENTITY=""`, none of the above runs there, and the development
entitlements are untouched, so the unsigned dev path and the dev daemon loop
work exactly as before.

### A disk image, not an installer package

Retreat ships as a signed, notarized, stapled **DMG** containing `Retreat.app`
and a symlink to `/Applications`. Recorded against the extension-activation
requirements, as the ticket asks:

- macOS refuses an `OSSystemExtensionRequest` from an app outside
  `/Applications`. A `.pkg` could put it there — but so does the drag, and the
  app already detects the case and says so
  (`SystemExtensionActivator.supportsActivation(fromBundleAt:)`).
- Everything privileged is registered **from inside the app during onboarding**
  (ticket 0012): the system extension by `OSSystemExtensionRequest`, the daemon
  by `SMAppService`. Both need the app running and a human at System Settings
  anyway, so an installer package would gain no privileged step — it would only
  add a second thing to sign, notarize and trust.
- A pkg's `preinstall`/`postinstall` scripts run as root. Retreat asking for
  root at install time, to do work it does not need root for, is exactly the
  trust it should not be spending (ADR 0008's "responsibility for a trustworthy
  installer").
- The drag-install is reversible by dragging back, which is the shape the
  uninstall story wants: the app bundle is the *replaceable* half.

Revisit only if a future component genuinely cannot be registered from within a
running app.

### Update feed hosting

- **The disk image** is a GitHub release asset:
  `https://github.com/redspringxyz/retreat/releases/download/v<version>/Retreat-<version>.dmg`.
- **The appcast** is a static file served from GitHub Pages:
  `https://redspringxyz.github.io/retreat/appcast.xml` — the URL
  `UpdaterConfiguration.placeholderFeedURL` already points at.

Chosen because ADR 0019 makes Retreat MIT-licensed and free: there is no
infrastructure to run, nothing to keep paid up, and the feed and the binary are
both public artifacts of a public repository. It costs one thing worth stating —
availability is GitHub's — and ADR 0017 already requires that a feed nobody can
reach never weakens an active Commitment.

**Neither is provisioned by this ticket.** No GitHub Pages site was created, no
release was published, and no key was generated. `Scripts/appcast-entry.sh`
writes `dist/appcast-item.xml` for a built image and prints it; publishing is a
human step.

### Key custody

Three secrets, none of them in this repository:

| Secret | Where it lives | If it leaks | If it is lost |
|---|---|---|---|
| Developer ID certificate + private key | login keychain of the release Mac | anyone can ship signed "Retreat" | revoke, re-issue, re-sign |
| App-specific password for notarization | `notarytool` keychain profile | notarization submissions only | make another one |
| Sparkle EdDSA private key | login keychain (`generate_keys`) | anyone can publish an update every installed Retreat accepts — including one with the Commitment rules removed | no future release can update existing installs; recovery means a hand-installed build carrying a new public key |

`Scripts/sparkle-keys.sh` drives Sparkle's `generate_keys`, refuses to run when
a key already exists, and writes nothing into the repository. Back the private
key up encrypted and offline, and treat it as being as sensitive as the
Developer ID key.

Forks generate their own — of all three (ADR 0019, story 95). Retreat's signing
identity and update key do not extend to modified distributions, and nothing in
the build tries to make them.

## Uninstalling

The supported uninstall is **Settings ▸ About ▸ Uninstall Retreat…**, and its
rule is ADR 0001's: while a Commitment is active it refuses, and says when
removal becomes available.

### The shape

```
UninstallCoordinator (app)                    RetreatDaemon --uninstall (root)
  status() ─▶ UninstallGate                     status() over XPC, or the
  confirm                                       root-owned durable record
  status() ─▶ UninstallGate  (again)               ─▶ UninstallGate
  deactivate the system extension                  ─▶ PrivilegedUninstall
  unregister the launch daemon                        stop the launchd job
  delete ~/…/Retreat (Websites, Groups)               remove /Library/…/Retreat
  hand over the privileged command                    remove the filter config
```

The split is not a design preference; macOS draws it. Deactivating a system
extension and unregistering an `SMAppService` job are accepted **only from the
app bundle that owns them**, and the daemon's records are root-owned and
readable by nobody else. So the app does what only the app can do, and the root
half does what only root can do.

**The gate is asked twice on the app side**, once before the confirmation goes
on screen and once after it comes back, because a dialog stays open for as long
as a person takes to read it and a Commitment can begin in that time. Nothing
suspends between the second ruling and the first removal.

**The refusal is daemon-enforced, and that is the point.** Skipping the user
interface — running `sudo ./Scripts/uninstall.sh` directly during a Commitment —
meets the same refusal inside the root process, over state the user interface
never sees. Stopping the daemon first does not help either: with the Mach
service silent, the ruling is read from the durable record, and powered-off time
does not consume a Commitment's remaining duration (ADR 0015), so an old record
is still an active Commitment. Records that cannot be read **refuse**, which is
the opposite of the daemon's start-up ladder (ADR 0018 fails open to keep a Mac
usable) and deliberately so: failing open costs enforcement Retreat cannot
deliver anyway, while permitting an uninstall it cannot justify would hand a
bypass to anyone able to damage a file.

Exit codes from `RetreatDaemon --uninstall`: `0` removed, `3` refused, `4`
permitted but something is still there, `77` not run as root.

### Why uninstall is not an XPC operation

The obvious design is a `uninstall` method on the daemon, refused while a
Commitment is active. It was rejected.

`DaemonOperation` enumerates the daemon's entire wire surface and
`ProtocolSurfaceTests` proves at runtime that no verb on it could weaken a
Commitment — "uninstall", "remove" and "disable" are in the forbidden list by
name. That property is structural: there is no capability to misuse, so no bug,
no future caller and no compromised client can reach one. A gated
remove-everything call would trade that for a runtime check, and runtime checks
are what the enumerated surface exists to stop relying on.

What that costs is honest to state: the privileged half runs as a **separate
root process**, so the in-app flow cannot finish the job itself and hands over
one command instead. A person who never opens Terminal ends with Retreat's
Commitment records — three JSON files, `0600`, root-owned, containing Scope
domains and Commitment metadata and nothing else (ADR 0011) — still at
`/Library/Application Support/Retreat`. The completion dialog says so plainly
rather than claiming a clean removal.

If that trade is judged wrong, the alternative is a gated XPC operation and an
amendment to the `DaemonOperation` contract — an explicit decision on issue #8's
privileged-topology ground, not a quiet addition.

## Deleting the app bundle during a Commitment (story 60)

Ticket 0016 was asked to check that deleting the replaceable UI does not stop
enforcement, and to document the finding rather than paper over it. The finding
is mixed, and it is a real platform tension.

**What survives.** An activated system extension is staged by macOS into
`/Library/SystemExtensions/` and runs from there. The filter configuration lives
in system preferences. The Scope lives in the root-owned enforcement directive.
None of those is inside `Retreat.app`, so dragging the app to the Trash mid-
Commitment leaves the filter running with the Scope it last adopted. Enforcement
continues, which is what story 60 asks for.

**What does not.** `SMAppService.daemon` registers the launchd job by
`BundleProgram` — a path *inside the app bundle*. That is what ties the daemon's
identity to the signed app, and it means a deleted bundle is a daemon that
cannot be launched again. The consequences, stated plainly:

- The Commitment's remaining duration stops being consumed, because the thing
  that consumes it is gone. The filter keeps enforcing the Scope it holds.
- Nothing arrives to disarm the filter at the End Time, because the End Time is
  reached by a daemon that no longer runs.
- Restoring `Retreat.app` restores the daemon, which recovers its checkpoint and
  expires the Commitment normally.

So deleting the app during a Commitment does not open a bypass — it does the
opposite, leaving enforcement in place with no authority to end it until the app
comes back. That is a **worse** failure than a bypass in one respect: a person
who deletes Retreat to escape a Commitment ends up stuck with the Scope until
they reinstall it, and the supported uninstall — which would have refused them
anyway — is the path they skipped.

This is exactly the tension issue #15's Further Notes preserve ("the dedicated
enforcement-host approach is provisional… deletion or disablement of the
enforcement host itself must still be proven against the ADR 0001 resistance
boundary"). It is **flagged for the issue #1 acceptance program**, not narrowed
away here. The candidate remedies, none of which this ticket implements:

1. Have the provider itself expire the Scope — give the enforcement directive an
   absolute expiry the provider honours without the daemon. Cheap, and it
   bounds the stuck state. It also weakens ADR 0015's "powered-off time does not
   count" if done carelessly, because the provider has only a wall clock.
2. Keep a root-owned copy of the daemon outside the bundle. Rejected on sight:
   it breaks the identity tie `SMAppService` exists to enforce, and reintroduces
   the `SMJobBless` world ADR 0008 left behind.
3. Accept it and make it visible — the reinstall path is a supported recovery,
   and Retreat says so in the resistance-boundary copy.

Case 12 of `docs/enforcement/lifecycle.md`'s matrix is the observation that
settles which. It needs the signed build this ticket produces.

## What this unblocks

The manual checklists in the other documents are all waiting on a signed,
notarized build. They are not repeated here; run them in this order once one
exists:

| Document | What it checks |
|---|---|
| `docs/enforcement/network-extension.md` § Manual verification | activation, the `curl` transcript, the no-history sweep, recovery from a damaged record |
| `docs/enforcement/validation.md` | the end-to-end enforcement check against `blocktest.redspring.dev` |
| `docs/enforcement/lifecycle.md` § Manual verification | the 12-case arm/disarm matrix — cases 11 and 12 need this build |
| `docs/design/updates.md` § Checks that still need a human | staged-update behaviour, the packet capture, the blocked-feed case |
| `docs/design/menu-bar.md` | the menu bar's live states on a real Mac |

## Release checklist

Nothing below has been run. Replace each box with the date and the output.

- [ ] `./Scripts/release.sh --check` passes (identity, both profiles, notary profile).
- [ ] `./Scripts/release.sh` completes. Record the `notarytool submit --wait` status.
- [ ] `xcrun stapler validate dist/Retreat-<version>.dmg` — paste the output.
- [ ] `spctl -a -vvv -t install dist/Retreat-<version>.dmg` — paste the output.
- [ ] `spctl -a -vv /Volumes/Retreat/Retreat.app` — paste the output. **This is
      acceptance criterion 1.**
- [ ] `codesign -d --entitlements :- /Volumes/Retreat/Retreat.app` and the same
      for the system extension and `Contents/MacOS/RetreatDaemon` — confirm the
      suffixed value on the extension and record what the daemon carries.
- [ ] Which daemon entitlement worked (`RETREAT_DAEMON_NETWORK_EXTENSION=1` or
      `0`), and what `readiness.filterIsArmed` reported for each.

## Fresh-machine walkthrough

A VM or a second Mac, macOS 15+, SIP at its standard setting. **Acceptance
criterion 2.** Record what actually happened beside each step.

1. **Install.** Mount the DMG, drag Retreat to Applications, eject, launch from
   `/Applications`. Expect: only macOS's own "downloaded from the internet"
   prompt — no unidentified-developer refusal.
2. **Onboard.** Expect exactly two macOS approval prompts: the system extension
   (System Settings ▸ General ▸ Login Items & Extensions ▸ Network Extensions)
   and the background item. Confirm with `systemextensionsctl list` that the
   extension is `[activated enabled]`.
3. **Prove it.** Onboarding's end-to-end test passes against
   `blocktest.redspring.dev` (`docs/enforcement/validation.md`).
4. **Commit.** Start a short Commitment — 10 minutes — whose Scope contains the
   test domain. Confirm `curl` to it fails at connect and an unrelated domain
   still works.
5. **Uninstall refusal.** Settings ▸ About ▸ Uninstall Retreat… Expect the
   refusal naming the End Time, and **nothing removed**: the extension is still
   `[activated enabled]`, the daemon still answers, `curl` to the scoped domain
   still fails.
6. **Uninstall refusal, the daemon layer.** `sudo ./Scripts/uninstall.sh`.
   Expect exit code 3 and the same refusal. **This is acceptance criterion 3.**
   Then stop the daemon (`sudo launchctl bootout system/com.redspring.Retreat.daemon`)
   and run it again: expect exit code 3 again, from the durable record.
7. **Delete the app bundle.** Move `Retreat.app` to the Trash while the
   Commitment runs. Expect `curl` to the scoped domain to keep failing (story
   60), and record what happens at the End Time — this is the finding above, and
   the observation issue #1 needs. Restore the app afterwards.
8. **Expiry.** Let the Commitment end. Expect the quiet expiry line, and the
   filter eligible to disarm.
9. **Uninstall.** Settings ▸ About ▸ Uninstall Retreat… Expect the confirmation,
   then the completion dialog listing what came off and the privileged command.
   Run it. Confirm afterwards:
   - `systemextensionsctl list` no longer lists Retreat;
   - System Settings ▸ Network ▸ Filters no longer lists Retreat;
   - `launchctl print system/com.redspring.Retreat.daemon` reports no such
     service;
   - `/Library/Application Support/Retreat` and
     `~/Library/Application Support/Retreat` are gone.
10. **Reinstall.** Install again and confirm a clean first run — onboarding from
    the top, no recovered Commitment.
