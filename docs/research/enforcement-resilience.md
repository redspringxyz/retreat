# Enforcement resilience: surviving deletion of Retreat.app

Research date: 2026-07-27. This note was prompted by a manual observation that
contradicts the prediction in `docs/distribution.md` § "Deleting the app bundle
during a Commitment (story 60)": **moving `Retreat.app` to the Trash during an
active Commitment ends blocking.** Story 60 predicted the opposite failure —
enforcement stuck on with no authority to end it.

That makes this an ADR 0001 boundary breach, not a documentation gap. ADR 0001
commits that "deleting the UI app bundle must not remove the daemon-held Scope
or stop enforcement," and dragging an app to the Trash is the most casual
bypass attempt available to the person the Commitment is meant to bind.

The headline finding is that this is documented Apple behaviour, so no amount of
care within the current architecture will fix it: **both** of Retreat's
privileged components are tied to the app bundle, and macOS deliberately tears
down system extensions when their app is deleted. The fix has to move an
enforcer out of the bundle. Apple sanctions a way to do that.

Sources are Apple documentation, Apple Developer Forums answers from DTS
(Quinn "The Eskimo!"), man pages read on macOS 15.7, competitor source code,
and practitioner write-ups (Howard Oakley, Patrick Wardle, Objective-See).
"Observation" reports what a source shows; "Inference for Retreat" is product
interpretation.

## Confidence legend

Every claim below carries one of these tags.

| Tag | Meaning |
| --- | --- |
| **[A]** | Confirmed by Apple documentation |
| **[S]** | Confirmed by reading source code |
| **[E]** | Confirmed by an experiment run during this research (macOS 15.7, SIP on) |
| **[P]** | Reported by practitioners, including DTS forum answers |
| **[X]** | Needs a hardware experiment — currently unresolved |

Apple's `developer.apple.com/documentation/*` pages render via JavaScript, so
several Apple facts below were corroborated through DTS forum threads or man
pages rather than fetched from the doc page directly. Those are tagged **[P]**
where the forum answer is the actual evidence.

## Why trashing the app ends enforcement

This is not a bug, an edge case, or a misconfiguration. It is documented Apple
behaviour, and story 60 simply missed it.

**Apple states it outright.** "Installing System Extensions and Drivers": "The
system automatically uninstalls any system extensions when the user deletes the
corresponding app." **[A]**
(<https://developer.apple.com/documentation/systemextensions/installing-system-extensions-and-drivers>)
WWDC 2019 session 702 says the same in the same breath as the reason there is no
uninstaller API: "If a user wishes to uninstall your application, when they move
it to the Trash, all of its extensions will automatically be deactivated, as
well." **[A]** (<https://developer.apple.com/videos/play/wwdc2019/702/>)

**The trigger is the Trash move, not emptying the Trash.** The
`systemextensionsctl(8)` man page documents the resulting state as "terminated
waiting for uninstall on reboot — Will be removed at the next computer
restart." **[A — man page]**

That state name is the correction story 60 needed. Story 60 reasoned that
because the staged extension lives in `/Library/SystemExtensions` rather than
inside the app, "dragging the app to the Trash mid-Commitment leaves the filter
running with the Scope it last adopted." The staged *copy* does survive until
the next restart — but the extension is **terminated** at the moment of the
Trash move. A terminated provider enforces nothing. The persistence story 60
found is the persistence of a file awaiting cleanup, not of a running filter.

So the sequence is: trash the app → the extension is deactivated and terminated
immediately, ending enforcement → the staged copy is purged at the next reboot.
Meanwhile the daemon that could object is itself unlaunchable, because its
`BundleProgram` path went into the Trash with everything else.

**Deactivation does require authentication, and that cannot be bypassed.**
Quinn (DTS), asked whether the Privacy & Security authorization prompt on a
deactivation request can be avoided, answered: "There is not." Calling
deactivate from a **root daemon still prompts** — "That's not surprising" —
because "if you're deploying this to normal users, it's important that the user
be in control of what's running on their Mac." Only MDM or configuration-profile
infrastructure can automate it. **[P — DTS]**
(<https://developer.apple.com/forums/thread/756369>)

**Inference for Retreat:** this is the one genuinely encouraging fact in the
whole picture. The bypass is not silent — it costs an admin authentication. But
it is still a single Finder drag plus a password, which is squarely inside the
"casual" band ADR 0001 promises to resist, and the person defeating a Commitment
is by definition the admin who knows the password.

**Two things remain unresolved. [X]**

1. **What happens if the user cancels the auth prompt?** Does the app stay in
   `/Applications` with the extension still active, or does the bundle land in
   the Trash with the extension orphaned but running? John Daniel flags this as
   explicitly untested on the forums. **[X]**
   (<https://developer.apple.com/forums/thread/133686>) This is the single most
   valuable experiment in the list below.
2. **Does `NEFilterProviderConfiguration` survive its provider?** No Apple
   document says. The expected outcome is that the saved configuration is torn
   down alongside deactivation, but it is undocumented. Whether a residual
   enabled configuration with no provider fails open or blocks all traffic is
   likewise unsettled: `NEFilterDataProvider` is architecturally fail-*closed*
   while a provider is present but has not yet returned a verdict **[A]**, and
   an extension marked untrusted can cause the system to "intentionally block
   all network traffic as a safety mechanism" **[P]**
   (<https://developer.apple.com/forums/thread/116177>) — but neither describes
   the provider-is-gone case. **[X]**

One incidental finding worth recording: trashing a *parent folder* containing
the app does **not** fire the deactivation flow, and orphans the extension
instead. **[P]** (<https://developer.apple.com/forums/thread/687519>) That is a
reported bug, not a supported behaviour, and not something to build on.

## What is actually tied to the app bundle

### The daemon: tied by design, with no escape hatch

`SMAppService` is documented as "an object the framework uses to control helper
executables that live inside an app's main bundle." **[A]**
(<https://developer.apple.com/documentation/servicemanagement/smappservice>)
`daemon(plistName:)` requires the plist to live in the calling app's
`Contents/Library/LaunchDaemons`. **[A]**
(<https://developer.apple.com/documentation/servicemanagement/smappservice/daemon(plistname:)>)
Apple's migration guide prescribes replacing the `Program` key with
`BundleProgram`, a path relative to the bundle. **[A]**
(<https://developer.apple.com/documentation/servicemanagement/updating-helper-executables-from-earlier-versions-of-macos>)
WWDC22 session 10096 states the premise plainly: "Since all agents and daemons
live inside your app bundle, you don't need to use an installer." **[A]**
(<https://developer.apple.com/videos/play/wwdc2022/10096/>)

Quinn confirms `BundleProgram` "only works when the job is installed via
`SMAppService` directly"; any non-`SMAppService` install must use
`Program`/`ProgramArguments`. **[P]**
(<https://developer.apple.com/forums/thread/771162>)

**There is no documented mechanism for an `SMAppService` daemon to survive its
app being relocated or deleted.** No API surface addresses it. **[A — absence]**

Worse, macOS does not clean up reliably either. Background items are tracked in
BackgroundTaskManagement (`/private/var/db/com.apple.backgroundtaskmanagement`,
inspectable with `sudo sfltool dumpbtm`), and ghost registrations from deleted
apps persist and need manual cleanup plus a reboot. **[P]**
(<https://eclecticlight.co/2023/07/04/how-to-diagnose-and-control-login-and-background-items/>)
A Mozilla VPN thread shows the working recovery procedure requires emptying the
Trash and waiting for the Login Items entry to disappear — BTM does not notice
trashing alone. **[P]** (<https://developer.apple.com/forums/thread/795022>)

Whether the running daemon process is killed on trash, keeps running until it
exits, or is relaunch-failed by launchd is **[X]** — Unix semantics say moving a
file does not kill a running process, but the launchd/BTM reaction is
undocumented.

### The system extension: tied by an Applications-directory rule

A `.systemextension` must live in `Contents/Library/SystemExtensions` of an app
bundle, **and that app must be installed in an Applications directory**, or
`OSSystemExtensionRequest` activation fails. **[A]**
(<https://developer.apple.com/documentation/systemextensions/installing-system-extensions-and-drivers>,
corroborated at <https://developer.apple.com/forums/thread/117707> and
<https://developer.apple.com/forums/thread/133499>) **[P]**

Retreat already encodes this rule in
[AppBundleLocation.swift](Retreat/Retreat/Enforcement/AppBundleLocation.swift).

Two consequences matter:

**Only the app *containing* the extension must be in `/Applications`.** It does
not have to be the UI app. A second, minimal "extension host" app is
architecturally permitted. **[P]**

**But `/Applications` is admin-writable by design.** Apple's own stated
rationale for the rule is that `/Applications` "can be modified by an admin user
without explicit authorization." **[P]** There is no supported way to put the
host app somewhere an admin cannot reach while still satisfying activation. A
second host app moves the target; it does not protect it.

## Making the bundle harder to delete

### Immutable flags buy less than they appear to

From `chflags(2)` on macOS 15.7: `UF_IMMUTABLE` "may be set or unset by either
the owner of a file or the super-user"; `SF_IMMUTABLE` "may only be set or unset
by the super-user." **[A — man page]**

Experiments run during this research on macOS 15.7: **[E]**

- `chflags uchg Test.app` makes `rm -rf` fail with "Operation not permitted" and
  `mv`/rename fail the same way. So `uchg` blocks both deletion and rename of
  the bundle.
- As the owner, `chflags nouchg Test.app && rm -rf Test.app` succeeds
  immediately.

The decisive fact is `kern.securelevel`, measured at **0**, with no normal-boot
mechanism on macOS to raise it — macOS replaced BSD's securelevel escalation
model with SIP, and `chflags(2)` never mentions securelevel. **[E]** Because
securelevel stays 0, root can clear `schg` in a normally booted session:
`sudo chflags noschg` simply works, with no Recovery Mode and no SIP change.
This is the opposite of FreeBSD, where `SF_IMMUTABLE` is unclearable at
securelevel ≥ 1.

**So `schg` buys nothing over `uchg` against an admin.** Oakley reaches the same
conclusion from the other direction, noting `schg` "can only be set or cleared
by the super-user, so isn't recommended for general use," and that even
immutable files can still be deleted by dragging to the Trash with a Finder
warning. **[P]**
(<https://eclecticlight.co/2026/05/30/protect-files-with-the-locked-or-immutable-flag/>)

SIP does not help: its filesystem protection is `SF_RESTRICTED` on Apple-owned
paths, and `/Applications` is not one of them. **[E]**

### Root ownership raises a prompt, not a wall

Dragging a root-owned app to the Trash prompts the admin for authentication and
then succeeds. **[P]** — the exact Finder dialog and outcome is **[X]**, since
Finder could not be driven headlessly during this research. Moving a *running*
app to the Trash is permitted; the bundle can be unlinked while its executable
is memory-mapped.

### Endpoint Security self-protection: gated, and circular anyway

Subscribing to `ES_EVENT_TYPE_AUTH_UNLINK` / `ES_EVENT_TYPE_AUTH_RENAME` and
returning `ES_AUTH_RESULT_DENY` for the bundle path is exactly how EDR products
protect themselves, and it is technically available. **[A]**
(<https://developer.apple.com/documentation/endpointsecurity>)

The gates are real:

- `com.apple.developer.endpoint-security.client` is a **restricted** entitlement
  requiring an embedded provisioning profile; codesign fails without it. **[A]**
  (<https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.endpoint-security.client>)
- The client must run as root, and the extension must be user-approved. **[P]**
- Approval is human-reviewed and human-granted, via a two-stage flow: first
  "Development only," then a separate request to enable Developer ID
  distribution. **[P]** (<https://developer.apple.com/forums/thread/714768>,
  <https://developer.apple.com/forums/thread/129007>)
- Practitioners report 5+ month waits, no escalation path, and no published
  criteria. **[P]**

Apple's framing for the entitlement is security, EDR, and anti-malware. **A
consumer self-binding commitment app is not the paradigm case.** Plausible, but
at real risk of a decline or a very long delay — and an admin can still disable
an approved extension in System Settings afterwards. Budget months and a
possible "no."

**And it would not even work here.** An Endpoint Security client is itself a
system extension, shipped inside an app bundle under the same rules as the
filter. WWDC 702's "all of its extensions will automatically be deactivated"
covers Endpoint Security exactly as it covers Network Extensions **[A]** — so
the deny-unlink client would be torn down by the very Finder operation it exists
to deny, in the same motion. Self-protection that lives inside the thing it
protects is not protection. This is disqualifying independently of the
entitlement question.

### Watchdogs that resurrect each other: don't

Two daemons reinstalling each other is a recognized malware persistence pattern;
Objective-See's KnockKnock exists to catalogue it. **[P]**
(<https://objective-see.org/products/knockknock.html>) Notarization is a
pre-ship scan and would likely not reject it up front, but Apple retains
post-hoc power to revoke the Developer ID certificate and the notarization
ticket, after which Gatekeeper blocks launch on every machine. That is a
catastrophic single point of failure for a directly-distributed app (ADR 0008).

A single transparent, user-consented, remove-with-friction daemon is the
defensible design. Covert mutual resurrection is not.

## Enforcement that survives the app going away

### PF firewall via a root LaunchDaemon — the SelfControl model

`pf` remains present and usable on macOS 15. **[E]** Rules loaded into a
dedicated named anchor coexist with Apple's ruleset and with the Application
Firewall. Because the daemon and the anchor files live outside any app bundle,
the block persists across quit, reboot, **and app deletion**. **[S]**

Limits are material: `pf` is **IP-based**, so Scope domains must be resolved to
addresses and maintained. CDNs, rotating and shared addresses, and DoH/DoT make
it leaky, and shared IPs cause collateral blocking of Websites outside the
Scope. **[A — `pf.conf(5)`]** An admin can `sudo pfctl -F all`, unload the
anchor, `launchctl bootout` the daemon, and delete the plist. It survives app
deletion; it does not survive a determined admin with a terminal.

### /etc/hosts — casual resistance only

Plain text, admin-editable with `sudo nano /etc/hosts`, domain-to-blackhole
only, and defeated by direct IPs or an alternate resolver. **[E]**

### DNS-level Network Extension providers — same fragility

`NEDNSProxyProvider` and `NEDNSSettingsManager` are NetworkExtension providers
shipped **inside an app bundle**, exactly like `NEFilterDataProvider`. When the
configuration or extension is removed the provider stops with
`NEProviderStopReasonConfigurationRemoved`. **[A]**
(<https://developer.apple.com/documentation/networkextension/nednsproxyprovider>,
<https://developer.apple.com/documentation/networkextension/nednssettingsmanager>)
Corroborated in Wardle, *The Art of Mac Malware* vol. 2 ch. 13. **[P]**
(<https://taomm.org/vol2/pdfs/CH%2013%20DNS%20Monitor.pdf>)

**Switching to DNS-level blocking would not fix the trash-the-app bypass.** It
reproduces it.

### Locally-installed configuration profiles — not lockable without MDM

A macOS third-party filter uses the `com.apple.webcontent-filter` payload with
`FilterType = Plugin` and `PluginBundleID` set to the filter extension's bundle
identifier. **[A]**
(<https://developer.apple.com/documentation/devicemanagement/webcontentfilter>,
<https://support.apple.com/guide/deployment/web-content-filter-payload-settings-depc77c9609/web>)

A user can install such a `.mobileconfig` manually, but:

- It still points at a plugin that lives in an app bundle, so it inherits the
  same fragility.
- `PayloadRemovalDisallowed = true` on a manually-installed profile still allows
  removal "by using administrative authority." True non-removable profiles
  require **MDM enrollment**, and un-enrollable MDM requires **supervision**
  (Automated Device Enrollment). **[A]**
  (<https://support.apple.com/guide/deployment/intro-to-mdm-profiles-depc0aadd3fe/web>,
  <https://developer.apple.com/forums/thread/734587>) **[P]**

ADR 0001 explicitly disclaims resistance to MDM, so this path is out of scope by
prior decision anyway.

### The Apple-sanctioned out-of-bundle daemon

This is the finding that matters most. A Developer ID app **can** install a root
LaunchDaemon outside its bundle, and DTS recommends it:

- Quinn's pinned "BSD Privilege Escalation on macOS": "an installer package can
  install a launchd daemon and thereby gain ongoing privileges," described as
  "by far the easiest solution." **[P]**
  (<https://developer.apple.com/forums/thread/708765>)
- The recipe: the pkg copies the launchd plist to `/Library/LaunchDaemons` using
  `Program`/`ProgramArguments` with an absolute path, and sets
  `AssociatedBundleIdentifiers` for Login Items attribution. Daemon
  installations outside the app bundle via pkg "are still fully supported."
  Best practice is the plist as a pkg payload, not a postinstall script. **[P]**
  (<https://developer.apple.com/forums/thread/771162>)
- `AssociatedBundleIdentifiers` for out-of-bundle plists is Apple-documented,
  requiring the helper's Team ID to match the associated app's. **[A]**
- Confirmed still working on macOS 13–15. **[P]**
  (<https://developer.apple.com/forums/thread/745720>)

Signing implications are benign: a Developer ID pkg must be signed with a
Developer ID Installer certificate and notarized, and every executable in its
payload must be Developer ID-signed with the hardened runtime — so the daemon
binary is necessarily validly signed and covered by the notarization ticket.
**[A]**
(<https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution>)

One trap: macOS 14+ launch constraints kill daemons on a code-signing identifier
mismatch with AMFI "Launch Constraint Violation." Pin `codesign --identifier` to
a stable value. **[P]** (<https://developer.apple.com/forums/thread/795022>)

**The daemon binary must be copied out of the bundle.** A binary left inside the
app but referenced absolutely from a pkg-installed plist dies with the bundle —
which is the current bug wearing a different hat.

## What competitors actually do

SelfControl is the only competitor with source-verifiable deletion survival, and
its README claims it outright: blocked sites stay blocked "even if you restart
your computer or delete the application." **[S]**
(<https://github.com/SelfControlApp/selfcontrol/blob/master/README.md#L9>)

The mechanism, read at master @ `34774c4`: **[S]**

1. **Privileged daemon outside the app bundle.** `SMJobBless` in
   `Common/SCXPCClient.m` (lines 200–204) copies the helper to
   `/Library/PrivilegedHelperTools` and installs the job in
   `/Library/LaunchDaemons`, with `RunAtLoad` and `KeepAlive` both true so
   launchd relaunches it if killed
   (`Daemon/org.eyebeam.selfcontrold.plist` lines 5–15).
2. **Enforcement state in system paths.** `/etc/hosts` between
   `# BEGIN SELFCONTROL BLOCK` markers (`HostFileBlocker.m`), plus a pf anchor
   at `/etc/pf.anchors/org.eyebeam` loaded from `/etc/pf.conf`
   (`PacketFilter.m`). Both survive the app.
3. **A self-healing integrity loop.** A 1-second checkup timer
   (`Daemon/SCDaemon.m` line 92) with a 15-second full integrity check
   (`SCDaemonBlockMethods.m` line 282); `checkBlockIntegrity` at line 342
   re-adds rules if pf or hosts lost them.
4. **A deliberate anti-permablock valve.** If settings show no active block, the
   daemon *removes* the block rather than enforcing forever — "tampering
   suspected" (lines ~289–312). Deleting the settings ends the block by design;
   deleting the app touches neither settings nor daemon.

Users corroborate the survival property from the annoyed side: issue #183
reports the hosts file "consistently reverting" after the app was removed.
**[P]** (<https://github.com/SelfControlApp/selfcontrol/issues/183>)

The closed-source competitors mostly try to **prevent** deletion rather than
survive it. Cold Turkey blocks its own uninstaller during a locked block **[A —
vendor]** (<https://getcoldturkey.com/support/user-guide/>). Freedom's
prevention is opt-in and best-effort, requiring Locked Mode plus manually adding
the uninstaller to the blocked apps list, and warns that trash-deletion "results
in an incomplete uninstall and the app may still run in the background." **[A —
vendor]**
(<https://support.freedom.to/en/articles/6116638-how-to-prevent-uninstallation-of-the-freedom-app>)
Focus documents force-kill and restart resistance but not deletion **[A —
vendor]** (<https://heyfocus.com/docs/v1/features/hardcore-mode/>). One Sec is a
friction tool with no persistence mechanism documented.

**Inference for Retreat:** the one competitor that keeps the promise Retreat
makes keeps it by putting the enforcer outside the bundle and having it heal
itself — not by protecting the bundle. Retreat currently does the opposite: both
privileged components are bundle-tied.

## The recommendation space

| Option | Closes the trash bypass? | Residual bypass | Policy/notarization risk | Cost | ADRs touched |
| --- | --- | --- | --- | --- | --- |
| **A. Accept and document** | No | The whole thing | None | None | Amends 0001 — a real retreat from the stated boundary |
| **B. Second "extension host" app in /Applications** | No | Trash the host app instead | None | Medium (second bundle, second notarization, onboarding copy) | 0008, 0014 |
| **C. Out-of-bundle root daemon via signed pkg** | Partly — daemon survives; extension still dies | Extension gone, so nothing enforces unless paired with D | Low — DTS-sanctioned | Medium (pkg pipeline replaces/augments DMG) | 0008 (installer), 0013 |
| **D. PF-anchor backstop maintained by that daemon** | **Yes** | `sudo pfctl -F all`, unload the daemon | Low | Medium-high (IP resolution, refresh, collateral-blocking care) | 0002 (IP vs domain), 0013, 0018 |
| **E. EndpointSecurity deny-unlink self-protection** | **No** — the ES client is itself a bundle-tied system extension, deactivated by the same delete | n/a | **High** — restricted entitlement, months, possible decline | High | 0001, 0008 |
| **F. C + D together, filter as primary** | **Yes** | Determined admin with a terminal — explicitly outside ADR 0001 | Low | High | 0008, 0013, 0018 |

## Recommendation

**Pursue F: an out-of-bundle root daemon installed by a signed, notarized pkg
(C), maintaining a pf-anchor backstop (D), with the `NEFilterDataProvider`
remaining the primary enforcement path.**

The reasoning:

**The daemon must leave the bundle regardless.** Every other option is built on
top of a privileged component that outlives the app, and today Retreat has none.
`SMAppService.daemon` cannot provide it — that is settled by Apple's own
documentation, not a gap in this research. The pkg route is DTS-recommended,
fully supported on macOS 13–15, and compatible with ADR 0008, which already
accepts "responsibility for a trustworthy installer and update path." The
distribution artifact changes from a DMG to a pkg (or a DMG containing one);
the direct-distribution decision itself is untouched.

**The pf backstop is what actually closes the bypass**, because it is the only
enforcement mechanism that survives the system extension being deactivated. The
causal chain matters: because the daemon now lives outside the bundle, it is
still running at the moment the filter is torn down, so it is in a position to
notice the provider has gone and raise the anchor. Neither half works alone — an
out-of-bundle daemon with no backstop has nothing to enforce with, and a pf
anchor with no surviving daemon has nobody to raise or lower it.

The backstop should be exactly that — a backstop, not the primary. Retreat's filter does
evidence-bounded hostname attribution (`RetreatFiltering`); pf can only match
addresses, so it is coarser and will over-block on shared IPs. That maps cleanly
onto a concept Retreat already has: **when the filter is gone and pf is
carrying the Scope alone, the Commitment is Degraded** — enforced, but not
verifiably at full fidelity, which is precisely what `CONTEXT.md` defines
Degraded to mean.

**This fits ADR 0018 rather than fighting it.** A pf anchor that denies only
resolved Scope addresses is not the "block all external traffic" hazard ADR 0018
guards against; that hazard belongs to allowlist-mode filtering, which Retreat
does not do. The fail-open rule still applies at the bottom: if no valid Scope
can be recovered at all, stop enforcing and say so.

**Copy SelfControl's anti-permablock valve.** Story 60 already identified the
stuck-forever failure as worse than a bypass in one respect. A daemon outside
the bundle with a pf backstop makes that failure *more* likely, not less, so the
valve is not optional: the durable Commitment record must carry an absolute End
Time the daemon honours, and a daemon that finds no valid active Commitment must
tear the anchor down rather than keep enforcing. This is the same instinct as
`ValidationProbe`'s self-expiry in
[EnforcementDirective.swift](RetreatCore/Sources/RetreatFiltering/EnforcementDirective.swift),
applied one level up.

**Drop E entirely.** This research started out treating Endpoint Security
deny-unlink as the strong-but-gated option. It is not gated so much as
circular: an ES client is a system extension in an app bundle, so Apple's
delete-deactivates-all-extensions rule removes the guard along with the thing it
guards. The months-long restricted-entitlement process is a second reason, not
the main one. Do not spend the application on it.

**Do not pursue B alone.** A second host app relocates the target without
protecting it, because `/Applications` is admin-writable by design. It is only
worth its cost if paired with C+D, and then it adds little.

**There is a cheap interim step if F cannot land before v1.** The gap between
what ADR 0001 promises and what Retreat does is currently invisible to the
person relying on it. Until an enforcer lives outside the bundle, the
resistance-boundary copy should name app deletion as a way out, in the same
plain voice the uninstall dialog already uses about leftover records. That is
not a fix, and it should not be mistaken for one — but shipping a stated
guarantee the product does not keep is worse than shipping a narrower one.

**Be honest about the remaining bypass.** After F, `sudo pfctl -F all` plus
`launchctl bootout` still ends enforcement. That is a determined admin working
in a terminal against a documented removal path, and ADR 0001 does not claim to
stop it. What F does buy is that the *casual* route — drag to Trash — no longer
works, which is the promise ADR 0001 actually makes and the one currently
broken.

## Hardware experiments that would settle the remaining unknowns

These need a signed, notarized build; several are the case-12 observations
`docs/enforcement/lifecycle.md` is already waiting on.

1. **Cancelling the authentication prompt.** The highest-value unknown. Trash
   `Retreat.app` during an active Commitment and **cancel** the prompt. Does the
   bundle stay in `/Applications` with the extension `[activated enabled]`, or
   does it land in the Trash with the extension orphaned? If cancelling cleanly
   aborts, the bypass costs a password every time and Retreat can say so
   honestly in the resistance-boundary copy.
2. **The prompting observation, recorded properly.** Repeat, this time
   confirming the prompt. Record macOS version, the prompt's exact wording,
   `systemextensionsctl list` before and after (expecting "terminated waiting
   for uninstall on reboot"), whether `curl` to a Scope domain succeeds
   immediately after the Trash move or only after reboot, and whether the filter
   remains listed in System Settings › Network › Filters. This is case 12 of
   `docs/enforcement/lifecycle.md`, and it should be recorded there as a
   **failure** against the story-60 expectation.
3. **The same as a standard, non-admin user.** If deletion is not permitted
   without admin rights at all, the practical exposure is narrower than ADR 0001
   assumes, and that is worth knowing before building anything.
4. **Daemon survival on trash.** With a running `SMAppService` daemon, trash the
   app: does the process keep running, when does launchd stop relaunching it,
   and what does `sudo sfltool dumpbtm` show before and after emptying the
   Trash?
5. **Does the filter configuration outlive the provider?** If
   `NEFilterProviderConfiguration` survives with a missing provider, does traffic
   fail open or stall? This determines whether a Degraded state is even
   observable from the daemon side.
6. **Launch constraints on a pkg-installed daemon.** Install a daemon binary to
   `/Library/PrivilegedHelperTools` via pkg on macOS 15 and confirm no AMFI
   Launch Constraint Violation, with `codesign --identifier` pinned.
7. **pf anchor coexistence.** Confirm a Retreat-named anchor survives alongside
   Apple's ruleset and the Application Firewall across sleep, network changes,
   and reboot, and measure how badly shared-IP collateral blocking bites on a
   realistic Scope.
