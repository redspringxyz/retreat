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
| `com.redspring.Retreat.filter.systemextension` | `com.redspring.Retreat.filter` | `Contents/Library/SystemExtensions/` — the copy `sysextd` activates |
| the same extension again | `com.redspring.Retreat.filter` | `Contents/Library/Helpers/RetreatDaemon.app/Contents/Library/SystemExtensions/` — the copy `NEFilterManager` resolves the provider from (issue #88) |
| `RetreatDaemon.app` (the daemon's wrapper) | `com.redspring.Retreat.daemon` | `Contents/Library/Helpers/RetreatDaemon.app`, holding `Contents/MacOS/RetreatDaemon` |
| launchd job | `com.redspring.Retreat.daemon` | `Contents/Library/LaunchDaemons/com.redspring.Retreat.daemon.plist` |

The extension's bundle and executable are named by its **bundle identifier**, not
by its target: `com.redspring.Retreat.filter.systemextension`, containing
`Contents/MacOS/com.redspring.Retreat.filter`. `sysextd` requires that — its
internal validation compares the identifier against the service path and refuses
a mismatch, which the app sees as the uninformative `extensionNotFound` (4) (DTS
[thread 133499](https://developer.apple.com/forums/thread/133499)). Retreat
shipped as `RetreatFilter.systemextension` until issue #69 and its extension
activated on no Mac at all. The naming comes from
`PRODUCT_NAME = "$(PRODUCT_BUNDLE_IDENTIFIER)"` on the `RetreatFilter` target,
with `PRODUCT_MODULE_NAME = RetreatFilter` pinned beside it so the Swift module
keeps its name and `NEProviderClasses` still resolves to the real principal
class `RetreatFilter.FilterDataProvider`.

The daemon is not a bare executable in `Contents/MacOS/`. It ships wrapped in an
app-like bundle, because that is the only structure that can carry a provisioning
profile, and a provisioning profile is the only thing that authorizes its
restricted entitlement — see "The daemon's restricted entitlement" below. The
launchd job's `BundleProgram` is
`Contents/Library/Helpers/RetreatDaemon.app/Contents/MacOS/RetreatDaemon`, and
`Scripts/uninstall.sh` and the command the in-app uninstall hands over both go
through the same path.

Team ID **TJ3XUYKKCF** (Redspring Software, LLC). The daemon's Mach service is
`com.redspring.Retreat.daemon`; the launchd label is the same string, and
`SMAppService.daemon(plistName:)` finds the job by the property list's file
name. `RetreatDaemonService` in `RetreatIPC` is the single source of all three,
and `DistributionTests` fails if the project stops agreeing with it.

Deployment target macOS 15 (ADR 0009): `MACOSX_DEPLOYMENT_TARGET = 15.0` in every
build configuration, which is what `LSMinimumSystemVersion` in the shipped bundles
reads. It said `15.7` until issue #67 — Xcode's default from the Mac the project
was created on — and a Mac running macOS 15.1 refused the DMG's app as "not
compatible with this Mac." `DistributionTests` now fails on any other number in the
project, and `release.sh` reads the floor back off the archived app and extension
before it notarizes anything. Universal by default — the Release
configuration builds for whatever `ONLY_ACTIVE_ARCH` leaves on, which for an
archive is both architectures. Issue #15's last testing decision stands: current
physical-Mac evidence is Apple silicon only, and release readiness has to add
Intel coverage or amend ADR 0009 rather than narrow the requirement quietly.

## Entitlements

| Target | Entitlement | Development value | Developer ID value |
|---|---|---|---|
| `Retreat` | `com.apple.developer.system-extension.install` | `true` | `true` |
| `Retreat` | `com.apple.developer.networking.networkextension` | *absent* | `content-filter-provider-systemextension` — **the container app needs it, see below** |
| `RetreatFilter` | `com.apple.developer.networking.networkextension` | `content-filter-provider` | `content-filter-provider-systemextension` |
| `RetreatDaemon` | `com.apple.developer.networking.networkextension` | `content-filter-provider` | `content-filter-provider-systemextension` — **authorized by the wrapper's embedded profile, see below** |

Two directories:

- `Retreat/Entitlements/` — development signing. What Xcode uses for the
  `xcodebuild` builds, the dev loop, and CI (which signs nothing at all).
- `Retreat/Entitlements/DeveloperID/` — what `Scripts/release.sh` applies when
  it re-signs the archive.

For the filter and the daemon the difference between the two is exactly the
suffix. For the app it is not: the Developer ID file carries a Network Extension
value the development file does not, and that asymmetry is deliberate (below).

A Network Extension shipped as a **system extension** under Developer ID must
carry the `-systemextension`-suffixed value; the plain value is for development
and App Store signing, and the Developer ID provisioning profiles carry the
suffixed one. The two must agree or the extension will not activate (Apple DTS,
[forum thread 737894](https://developer.apple.com/forums/thread/737894)).

**No Apple approval is needed.** The Network Extension request form covers
`NEHotspotHelper`-class APIs. Content filters have been generally available for
Developer ID distribution since macOS 10.15. The capability is enabled on both
App IDs and both provisioning profiles exist — see `Signing/README.md`.

### The container app carries the Network Extension entitlement too

The same DTS thread requires the Network Extension entitlement on **the app that
hosts the extension** as well as on the extension itself. Retreat's app runs no
provider, and the entitlements file reasoned from that — "there is nothing to
suffix" — which shipped a build whose extension could never activate (issue #60).
`sysextd` refused every request without logging why, and the app saw
`extensionNotFound` (4). The App ID and the app's Developer ID provisioning
profile already authorize `content-filter-provider-systemextension` — checked
against the profile in `Signing/` — so the fix was the entitlements file alone.

**The development file is left without the value.** Development builds are
signed for development or not signed at all, and never activate the real
extension, so nothing there has been observed to need it. That is reasoning, not
an observation: if a development-signed build in developer mode
(`systemextensionsctl developer on`, which needs SIP off — see Troubleshooting
below) ever meets the same refusal, the answer is
the plain `content-filter-provider` value in `Retreat/Entitlements/Retreat.entitlements`,
and this paragraph should be replaced by what was seen.

`Scripts/release.sh` checks the signed app for **both** entitlements after
signing and fails the build, naming issue #60, if either is missing — before a
disk image exists to be notarized or installed.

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

The daemon arms and disarms the content filter configuration through
`NEFilterManager` (ADR 0014), which needs
`com.apple.developer.networking.networkextension`. That entitlement is
**restricted**: signing an executable with it means nothing unless a provisioning
profile authorizes it, and only *bundles* embed provisioning profiles.

**Both shapes of a bare-executable daemon were tried, and neither ships.**
Observed 2026-07-26 on the walkthrough Mac, macOS 15.7 (issue #73; the dated
comments on issue #32 carry the raw output).

*Signed with the entitlement*, a Developer ID daemon with no profile is killed by
AMFI at exec:

- direct execution exits **137** (SIGKILL);
- under launchd it became a spawn loop at the 10-second throttle — `launchctl
  print` reported `runs = 822`, `last exit code = 78: EX_CONFIG`;
- onboarding's enforcement test hung forever on the XPC call queued against a
  daemon that never stayed alive.

*Signed without it*, the daemon runs, answers XPC — and enforces nothing.
`--report-status` reported `filterIsArmed: false`, `validation:
failed(connectionNotDropped)` and `enforcement: degraded(pathUnverified)`, and
`NEFilterManager.removeFromPreferences()` refused the uninstall path with
**permission denied**. A root process without the entitlement can neither save
nor remove a filter configuration.

#### The wrapper

So the daemon is wrapped. Apple's [Signing a daemon with a restricted
entitlement](https://developer.apple.com/documentation/xcode/signing-a-daemon-with-a-restricted-entitlement)
documents the structure, and DTS states it is *the* way to ship a daemon that
uses a restricted entitlement (forum threads 129596, 759103): build the daemon
from an **app** target, strip everything app-specific out of it, and let the
resulting bundle carry the profile.

```
Retreat.app/Contents/Library/Helpers/RetreatDaemon.app/
  Contents/
    Info.plist
    Library/
      SystemExtensions/
        com.redspring.Retreat.filter.systemextension   ← issue #88
    MacOS/
      RetreatDaemon
    PkgInfo
    Resources/                       (RetreatCore's public-suffix-list bundle)
    _CodeSignature/
    embedded.provisionprofile        ← the point of the whole exercise
```

The rules the shape has to keep, and where each is held:

| Rule | Held by |
|---|---|
| Bundle identifier matches the App ID the profile is minted for (`com.redspring.Retreat.daemon`) | `PRODUCT_BUNDLE_IDENTIFIER`, and `release.sh` reads the signed `Identifier=` back |
| Hardened Runtime on, App Sandbox off | `ENABLE_HARDENED_RUNTIME = YES`, `ENABLE_APP_SANDBOX = NO` |
| No app-specific Info.plist keys — `NSPrincipalClass`, `NSMainStoryboardFile`, `NSSupportsSuddenTermination`, `NSSupportsAutomaticTermination`, `CFBundleIconFile` | no `INFOPLIST_KEY_…` setting declares any; `DistributionTests` fails if one appears |
| `BundleProgram` points at the executable inside the wrapper | the launchd property list, checked against the staged app by `release.sh` |
| The wrapper holds its own copy of the system extension, so `NEFilterManager` can resolve the provider | the RetreatDaemon target's "Embed System Extensions in the daemon wrapper" copy phase; `release.sh` fails if it is absent (issue #88) |

**The wrapper is packaging and nothing else.** The daemon is still a plain root
process: it links no AppKit, has no principal class, opens no window, and ADR
0013's authority split is untouched. `Bundle.main` inside it now resolves to the
wrapper rather than to `Retreat.app`, which is why `RetreatCore`'s public suffix
list travels in the wrapper's own `Contents/Resources`.

`Scripts/release.sh` assembles it inside-out: stage the archive, copy
`Signing/Retreat_Daemon_Developer_ID.provisionprofile` to
`Contents/Library/Helpers/RetreatDaemon.app/Contents/embedded.provisionprofile`
and `Signing/Retreat_Filter_Developer_ID.provisionprofile` to the extension
inside the wrapper, then sign in that order: the extension inside the wrapper,
the wrapper with `DeveloperID/RetreatDaemon.entitlements`, the app's own copy of
the extension, the app. After signing it reads
`content-filter-provider-systemextension` back off the **wrapped executable** —
the file AMFI checks — and fails the build naming issue #82 if it is absent.
`RETREAT_DAEMON_NETWORK_EXTENSION` now defaults to `1`; `=0` still signs the
unentitled shape, and the script warns that it cannot arm the filter.

**A third profile is needed, and it is a human step.** An App ID for
`com.redspring.Retreat.daemon` with the Network Extensions capability, and a
Developer ID provisioning profile minted for it, saved as
`Signing/Retreat_Daemon_Developer_ID.provisionprofile` (gitignored like the other
two). `./Scripts/release.sh --check` names the file, says what it is for, and
builds nothing without it.

#### The outcome

**Observed 2026-07-26 on the walkthrough Mac: the wrapper works.** The
profile-carrying daemon saved the filter configuration on its own —
`--report-status` reported the arming half true — so the entitlement was the
whole of issue #73, and no part of issue #82's stage 2 is needed. ADR 0013 and
ADR 0014 stand unchanged, and the *initial* save does not need a UI process.

Recorded and **not** implemented: keeping the filter permanently enabled so the
daemon never touches `NEFilterManager`. It sidesteps the entitlement by amending
ADR 0014 — the provider would see flows while Retreat is idle, which is the
overhead and the privacy exposure that ADR chose against.

#### The provider the daemon resolves (issue #88)

The same run showed what the wrapper cost. `NEFilterManager` resolves
`providerBundleIdentifier` **inside the calling process's own bundle**: it looks
for `Contents/Library/SystemExtensions` and `Contents/PlugIns` there and computes
the provider's designated requirement from what it finds. Before #82 the daemon
was a bare executable in `Retreat.app/Contents/MacOS/`, so its `Bundle.main` was
`Retreat.app` and the lookup would have succeeded — but it had no authorized
entitlement and could not arm at all. The wrapper gave it the entitlement and
took away the discovery:

```
RetreatDaemon: (NetworkExtension) Current bundle
  (…/RetreatDaemon.app) does not have a SystemExtensions directory
nesessionmanager: NESMFilterSession[Retreat]: Missing providerBundleIdentifier
  (com.redspring.Retreat.filter) or designated requirement ((null))
nesessionmanager: System Extension - Content filter provider is not installed
```

So the wrapper carries its own copy of the extension, at
`Contents/Library/Helpers/RetreatDaemon.app/Contents/Library/SystemExtensions/com.redspring.Retreat.filter.systemextension`.
The app keeps the copy it always had — that is the one `sysextd` activates, from
`/Applications`, which is the only place it accepts an activation from. Both
copies are the same bundle, given the same profile and signed with the same
entitlements and identity, so the designated requirement computed from either is
the same one.

The copy phase belongs to the **RetreatDaemon** target, not to `release.sh`, so
CI, `Scripts/dev-daemon.sh` and the release all produce one layout. `release.sh`
signs it first — extension inside the wrapper, wrapper, the app's extension, app
— because signing a bundle seals what is inside it, and then reads the
identifier and the entitlement back off the wrapper's copy.

The cost is a duplicated bundle of roughly 640 KB in every download.

**Verified here:** the copy phase produces the layout (unsigned CI build), and
`codesign --verify --deep --strict` accepts the doubly-nested shape and rejects a
tampered inner extension (ad-hoc signature, `--options runtime`).
**Not verified here:** that Developer ID signing and notarization accept it, that
`nesessionmanager` then resolves the provider, and that `sysextd` does not object
to a second copy of the same extension inside the app. Those need a signed build
on the walkthrough Mac — record the result on issue #88.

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
- `Signing/Retreat_App_Developer_ID.provisionprofile`,
  `Signing/Retreat_Filter_Developer_ID.provisionprofile` and
  `Signing/Retreat_Daemon_Developer_ID.provisionprofile` (all gitignored —
  download them again on a fresh machine; the daemon's has to be *created* first,
  see "The daemon's restricted entitlement");
- a `notarytool` keychain profile (default name `retreat-notary`).

`./Scripts/release.sh --check` runs the preflight alone and builds nothing.
`--skip-notarize` is a packaging dry run only. macOS can launch the signed app
and still reject its system extension with code 8, even on the build Mac.
Use the notarized image for fresh-install tests and distribution.

`Scripts/ship.sh <minor|major|MAJOR.MINOR>` is the whole release as one
deliberate command: the version bump (committed — versions are two-part;
the build number carries the ordering Sparkle compares), the test suites, this
pipeline, the pushed tag, the GitHub release, and the appcast publish — with
one confirmation up front and nothing public until the image is notarized and
stapled. It sequences the stage scripts and re-implements none of their
refusals; a partial failure resumes by re-running it with the explicit
version. `--dry-run` prints the plan and preflight and changes nothing.

**A verification that fails must have read everything.** The script runs under
`set -o pipefail`, where a check that stops reading its input — `grep -q`,
`head`, `grep -m1` — leaves the tool upstream of it to die of SIGPIPE; the
pipeline's status becomes 141, and the `||` beside it reads that as "the check
did not pass". That happened on a correct build (issue #86): the daemon
wrapper's `Identifier=` is line 2 of `codesign --display --verbose=2`'s
fourteen, so `grep -q` matched, exited, and the check failed *because* it
matched. Every check now consumes all of its input — `grep … >/dev/null`,
`sed -n '1p'` — the rule is written beside `set -euo pipefail` in the script,
and `DistributionTests` holds every script in `Scripts/` to it. A verification
failure you can disprove by hand is worth re-reading for this shape first.

**The script deletes its own copies of the app** — `.build/release/stage`,
`.build/release/dmg` and `.build/release/DerivedData` — once the disk image is
built and signed, so a release stops leaving extra `Retreat.app`s for
LaunchServices to resolve against (issues #60 and #71, and the stale-copies note
below). The archive step passes `-derivedDataPath "$BUILD/DerivedData"` for that
reason: without it, `xcodebuild` writes
`ArchiveIntermediates/…/InstallationBuildProductsLocation/Applications/Retreat.app`
into the shared `~/Library/Developer/Xcode/DerivedData`, where LaunchServices
registers it and it outlives the release. Only on the success path: a run that
fails during signing exits first and leaves all three in place to look at.
`.build/release/Retreat.xcarchive` is kept on purpose, for its dSYMs.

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

- **The appcast** is `https://updates.retreat.computer/appcast.xml`: a
  static file in the `retreat-updates` R2 bucket on the Redspring Cloudflare
  account, served through the custom domain bound to it (TLS 1.2 minimum,
  which also satisfies ATS). `UpdaterConfiguration.feedURL` is that URL, and
  `SparkleUpdater` answers it to Sparkle from code.
- **The disk image** lives beside it in the same bucket:
  `https://updates.retreat.computer/Retreat-<version>.dmg`, plus a
  stable alias `…/Retreat.dmg` that `publish-appcast.sh` re-points at every
  published release. The marketing site links the alias, so shipping never
  needs a site edit; the feed's enclosures keep the versioned names, because
  an appcast item must point at bytes that never change under it.

The feed URL is baked into every shipped build, so it lives on a domain
Retreat controls — moving a feed means shipping one last update at the old
URL, which is the one migration this choice never forces. The image was going
to be a GitHub release asset, and the first release corrected that plan
(observed 2026-07-29): the repository is **private**, and a private
repository's release assets answer 404 to the anonymous download every
installed Sparkle makes — `publish-appcast.sh`'s enclosure check refused the
feed before any install could be pointed at it. R2 serves both files with no
egress charge; the GitHub release remains the tag-and-notes record, and
becomes a working mirror if the repository goes public (ADR 0019 intends it
to). What this hosting costs is honest to state — a Cloudflare account and
the `retreat.computer` domain have to stay alive (and `updates.retreat.redspring.xyz`
stays bound to the same bucket: builds through 1.1 (2) baked that feed URL in,
and it is what carries them onto the new domain) — and ADR 0017 already requires
that a feed nobody can reach never weakens an active Commitment.

Publishing is a human step with a script: `Scripts/appcast-entry.sh` writes
`dist/appcast-item.xml` for a built image, and `Scripts/publish-appcast.sh`
uploads the image and then the merged feed — in that order, so no moment
exists in which the feed offers bytes that are not up yet — after refusing an
unsigned item and a version the feed already carries. Nothing publishes as a
side effect of building.

One consequence to keep in view while the repository is private: the appcast's
`releaseNotesLink` points at the GitHub release page, and the in-app "Release
Notes" button opens it. Anonymous visitors get a 404 until the repository is
public — flip it before the first release that *offers* an update (the second
one), or the button opens a page nobody outside the org can read.

### Key custody

Three secrets, none of them in this repository:

| Secret | Where it lives | If it leaks | If it is lost |
|---|---|---|---|
| Developer ID certificate + private key | login keychain of the release Mac | anyone can ship signed "Retreat" | revoke, re-issue, re-sign |
| App-specific password for notarization | `notarytool` keychain profile | notarization submissions only | make another one |
| Sparkle EdDSA private key | login keychain (`generate_keys`) | anyone can publish an update every installed Retreat accepts — including one with the Commitment rules removed | no future release can update existing installs; recovery means a hand-installed build carrying a new public key |
| Cloudflare access to the `retreat-updates` bucket (wrangler login or a scoped R2 token) | the release Mac | anyone can swap the hosted appcast — but every item is EdDSA-signed, so the worst a feed-only attacker can do is withhold or replay updates, not forge one | rebind the domain or re-mint the token in the Cloudflare dashboard |

`Scripts/sparkle-keys.sh` drives Sparkle's `generate_keys`, refuses to run when
a key already exists, and writes nothing into the repository. Back the private
key up encrypted and offline, and treat it as being as sensitive as the
Developer ID key.

Forks generate their own — of all three (ADR 0019, story 95). Retreat's signing
identity and update key do not extend to modified distributions, and nothing in
the build tries to make them.

## Troubleshooting: an activation `sysextd` refuses without logging a reason

A failed activation looks like this from the outside: `sysextd` logs

```
sysextd: attempting to realize extension with identifier com.redspring.Retreat.filter
```

the request is refused, and the app sees
`OSSystemExtensionErrorExtensionNotFound` (4). **The refusal can log no reason at
all.** Observed 2026-07-26: about 2.5 ms from that line to the client error, with
nothing between them naming a cause. Start from the causes below because they are
cheap to check, not because anything in the log pointed at them.

### The `no policy` lines are not about the app's location

```
sysextd: … no policy, cannot allow apps outside /Applications
```

An earlier version of this section (PR #61) read that line as a policy refusal
aimed at where the app was installed. **That reading was wrong, and this section
is the correction.** `no policy, …` lines are informational notes that **no MDM
configuration profile exists**, printed while `sysextd` answers its own policy
questions — this one being the default answer to `allowAppsOutsideDefaultLocation`,
printed whether or not any app's location is in question.

The evidence, from the same Mac on 2026-07-26: a plain `systemextensionsctl list`
— no activation, nothing refused — logged

```
sysextd: no policy, the extension should be removalbe with an auth      (×3)
```

quoted with Apple's typo, on a Mac whose only installed extension is
`[activated enabled]` and working. So the line is routine MDM-absence logging. It
is not evidence for or against any of the causes below, and it says nothing about
whether the app is in `/Applications`.

### Developer mode is not available with SIP engaged

`sudo systemextensionsctl developer on` refuses outright while SIP is at its
standard setting (observed 2026-07-26), and turning SIP off on a primary machine
is not a casual step. No diagnosis here should be planned around developer mode
being available.

### Causes seen so far

All three of these were observed, and each is worth checking first because each
takes one command. None of them is indicated by the location line above.

1. **The container app is missing the Network Extension entitlement** (issue
   #60). Check it directly:
   `codesign -d --entitlements :- /Applications/Retreat.app` must show
   `content-filter-provider-systemextension`, not just
   `com.apple.developer.system-extension.install`. `Scripts/release.sh` fails the
   build when it does not, so a DMG built by the current script cannot reach a
   Mac in this state.
2. **The installed app is not notarized.** `spctl -a -vv /Applications/Retreat.app`
   saying `rejected, Unnotarized Developer ID` produces the *same* refusal, and
   the log does not distinguish it from cause 1. A Developer ID system extension
   host takes the strictest policy path there is, and notarization is part of it.

   **Never re-sign the installed app in place** to add an entitlement. It works,
   and it un-notarizes the app, so the gate simply refuses for the other reason
   and nothing appears to have changed. Entitlement and notarization land
   together or not at all — which means through `Scripts/release.sh`.
3. **The extension's bundle and executable are not named by its bundle
   identifier** (issue #69). This was the cause of issue #65's refusal, and it
   logs nothing at all. One command:

   ```
   /usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' -c 'Print :CFBundleIdentifier' \
       /Applications/Retreat.app/Contents/Library/SystemExtensions/*.systemextension/Contents/Info.plist
   ```

   The two must be the same string. See § Components and identifiers for the
   rule and how the project satisfies it.

What to look at, on the Mac that refused:

```
log show --last 15m --predicate 'process == "sysextd"' --info
systemextensionsctl list
spctl -a -vv /Applications/Retreat.app
codesign -d --entitlements :- /Applications/Retreat.app
```

### Stale copies of the app

Every copy of `Retreat.app` on the disk gets registered with LaunchServices, and
which one macOS resolves is then a question rather than a fact. This repository's
workflow produces them constantly:

- `~/Library/Developer/Xcode/DerivedData/Retreat-*/Build/Products/` — one per
  build, and one *per agent worktree*. **`release.sh` no longer contributes
  here**: since issue #71 its archive step passes `-derivedDataPath`, so the
  `ArchiveIntermediates/…/Applications/Retreat.app` that reappeared after every
  release build — surviving three manual cleanups on 2026-07-26 — now lands in
  `.build/release/DerivedData` and is deleted with the rest of the staging. Any
  `Retreat-*` directory still in the shared DerivedData came from Xcode or from
  a plain `xcodebuild`, not from a release;
- `.build/release/stage`, `.build/release/dmg` and `.build/release/DerivedData`
  (all three removed by `release.sh` on success — the first two since issue #60,
  the third since #71) and `.build/release/Retreat.xcarchive`;
- `.build/dev-daemon` from `Scripts/dev-daemon.sh`;
- **mounted release disk images** — each mount registers
  `/Volumes/Retreat*/Retreat.app`;
- the Trash, which registers like anywhere else.

Cleanup, from the repository root:

```
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

hdiutil detach /Volumes/Retreat                       # every mounted image
rm -rf ~/Library/Developer/Xcode/DerivedData/Retreat-*
rm -rf .build/release/stage .build/release/dmg .build/release/DerivedData
rm -rf .build/release/Retreat.xcarchive
rm -rf .build/dev-daemon
# empty the Trash of Retreat.app copies as well

"$LSREGISTER" -dump | grep -i 'Retreat.app'           # what macOS still knows
"$LSREGISTER" -u <each stale path it still lists>
"$LSREGISTER" -f /Applications/Retreat.app            # re-register the real one
```

**What was actually there, 2026-07-26:** LaunchServices held roughly thirty
registered copies of `Retreat.app` — agent-worktree DerivedData, `release.sh`
staging, disk images mounted over and over, and the Trash. After the cleanup
above, Spotlight and LaunchServices know exactly one copy.

**This cleanup did not fix issue #60, and it did not fix the refusal in issue
#65** — the missing entitlement was the gate in #60, and the refusal survived a
clean LaunchServices database in both. It is here because it removes a real
ambiguity while you are diagnosing one, not because it is a remedy.

### Resolved: the refusal none of the above explained (issue #65)

The walkthrough Mac's `extensionNotFound` (4) with no reason logged was **cause 3
above**: the extension's bundle and executable were named `RetreatFilter` while
its identifier is `com.redspring.Retreat.filter`, and `sysextd` refuses that
mismatch silently (issue #69, fixed in PR #70; Apple DTS
[thread 133499](https://developer.apple.com/forums/thread/133499)). After the
rename the extension reaches `[activated enabled]` on that Mac, approval prompt
and all — observed 2026-07-26. The rule itself, and how the project satisfies it,
is in § Components and identifiers rather than repeated here.

The two hypotheses this section used to carry were both falsified by the fix:

- **An SDK newer than the OS.** An SDK-matched rebuild (Xcode 16.4, `DTSDKName
  macosx15.5`) failed identically *before* the rename, and the macOS-26-SDK build
  activates *after* it. The macOS 15+ floor of ADR 0009 is under no pressure from
  the toolchain.
- **This Mac's state.** A pristine macOS 15.1 Mac failed identically before the
  rename.

## Upgrading across the daemon's move into its wrapper (issue #82)

**Every install carrying a pre-#82 build needs one full removal cycle. Installing
over the top does not do it.** This is a one-time migration, not a property of
Retreat's updates: the daemon's path is stable from #82 onward, and ordinary
future updates do not hit it.

**What goes wrong.** Issue #82 moved the daemon's executable from
`Contents/MacOS/RetreatDaemon` to
`Contents/Library/Helpers/RetreatDaemon.app/Contents/MacOS/RetreatDaemon`.
Background Task Management stores the *resolved executable path* in the record it
holds for a registration, and installing a new app over an old one does not make
it re-read that path from the new bundle's launchd job. So launchd goes on
pointing at a program that is no longer there: nothing execs, no daemon runs, and
`SMAppService.status` reports `enabled` throughout.

Observed on a **fresh install of the PR #89 build**, 2026-07-27 ~07:11, with a
correct launchd job inside the new bundle — `sfltool dumpbtm` still reported:

```
URL: Contents/Library/LaunchDaemons/com.redspring.Retreat.daemon.plist
Executable Path: Contents/MacOS/RetreatDaemon
Generation: 7
Disposition: [enabled, allowed, visible, notified]
```

Generation 7 was the *same record* from the night before. The reinstall inherited
it.

**The app cannot repair this by itself.** `BackgroundItemApprovalSource.requestApproval()`
attempts registration only from `notRegistered` or `notFound`, and this record
reads `enabled`, so it returns early — `enabled` is exactly the answer that hides
the problem. Re-registering to update the record is the open half of issue #79
and is deliberately not implemented here (it has to be gated on no Commitment
being active). What *is* implemented is the honest naming: onboarding's
enforcement test now reports `daemonApprovedButNotRunning` when macOS reports the
background item approved, this bundle's `BundleProgram` is on disk, and the
daemon still does not answer — and it prints the cycle below instead of sending
someone to System Settings, where nothing is wrong.

**The one sequence observed to clear it.** Uninstall-and-relaunch alone does not;
the restart is what makes macOS drop the orphaned record.

```
# 1. The supported uninstall, from the app: Settings ▸ About ▸ Uninstall Retreat…
#    Then the command it hands over (equivalently, from a checkout):
sudo "/Applications/Retreat.app/Contents/Library/Helpers/RetreatDaemon.app/Contents/MacOS/RetreatDaemon" --uninstall
#    or:  sudo ./Scripts/uninstall.sh /Applications/Retreat.app
#    Exit codes: 0 removed, 3 refused (a Commitment is active), 4 partly, 77 not root.

# 2. Delete the app and empty the Trash — a copy in the Trash is still a
#    registered copy (§ Stale copies of the app).
rm -rf /Applications/Retreat.app
osascript -e 'tell application "Finder" to empty trash'

# 3. Confirm nothing is left before restarting.
sfltool dumpbtm | grep -A6 -i retreat        # expect no Retreat record
sudo launchctl print system/com.redspring.Retreat.daemon   # expect "Could not find service"

# 4. Restart. This is the step that cannot be skipped.
sudo shutdown -r now

# 5. Install the new build, launch it from /Applications, and onboard from the
#    top. Confirm the record now names the wrapped executable:
sfltool dumpbtm | grep -A6 -i retreat
#    expect: Executable Path: Contents/Library/Helpers/RetreatDaemon.app/Contents/MacOS/RetreatDaemon
```

**Who this applies to:** the maintainer's Mac, the macOS 15.1 test Mac, and any
tester carrying a build from before #82. A tester who skips it gets an app that
onboards to the enforcement test and stops there — which is why the state is
named in the UI rather than left as "couldn't reach its background item".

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
| `docs/enforcement/validation.md` | the end-to-end enforcement check against `blocktest.retreat.computer` |
| `docs/enforcement/lifecycle.md` § Manual verification | the 12-case arm/disarm matrix — cases 11 and 12 need this build |
| `docs/design/updates.md` § Checks that still need a human | staged-update behaviour, the packet capture, the blocked-feed case |
| `docs/design/menu-bar.md` | the menu bar's live states on a real Mac |

## Release checklist

Nothing below has been run. Replace each box with the date and the output.

- [ ] `./Scripts/release.sh --check` passes (identity, all three profiles, notary
      profile). The daemon profile has to be created before this can pass — see
      "The daemon's restricted entitlement".
- [ ] `./Scripts/release.sh` completes. Record the `notarytool submit --wait` status.
- [ ] `xcrun stapler validate dist/Retreat-<version>.dmg` — paste the output.
- [ ] `spctl -a -vvv -t install dist/Retreat-<version>.dmg` — paste the output.
- [ ] `spctl -a -vv /Volumes/Retreat/Retreat.app` — paste the output. **This is
      acceptance criterion 1.**
- [ ] `codesign -d --entitlements :- /Volumes/Retreat/Retreat.app` and the same
      for the system extension and
      `Contents/Library/Helpers/RetreatDaemon.app/Contents/MacOS/RetreatDaemon` —
      confirm the suffixed value on all three (issues #60 and #82).
- [ ] `codesign -d --verbose=4 /Volumes/Retreat/Retreat.app/Contents/Library/Helpers/RetreatDaemon.app`
      — confirm `Identifier=com.redspring.Retreat.daemon` and that
      `embedded.provisionprofile` is sealed inside.
- [ ] `codesign --verify --deep --strict --verbose=2 /Volumes/Retreat/Retreat.app`
      — the extension inside the wrapper is nested code inside nested code, and
      only a Developer ID signature can answer whether Gatekeeper accepts it
      (issue #88). An ad-hoc signature of the same layout does.
- [ ] `codesign -d --verbose=4 /Volumes/Retreat/Retreat.app/Contents/Library/Helpers/RetreatDaemon.app/Contents/Library/SystemExtensions/com.redspring.Retreat.filter.systemextension`
      — confirm `Identifier=com.redspring.Retreat.filter`, the same as the app's
      copy. `NEFilterManager` computes the provider's designated requirement
      from this one (issue #88).
- [ ] After onboarding, `log show --predicate 'process == "nesessionmanager"'`
      contains no "Content filter provider is not installed", and a provider
      process is running. Record it on issue #88 either way.
- [ ] `systemextensionsctl list` shows **one** activated extension, not two —
      the wrapper's copy is there for `NEFilterManager` to read, and `sysextd`
      must still activate only the app's (issue #88).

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
   `blocktest.retreat.computer` (`docs/enforcement/validation.md`).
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
