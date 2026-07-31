# Onboarding

Ticket 0012 (issue #28). The linear, resumable four-step flow that stands
between a fresh install and the first Commitment: **Welcome → Install &
authorize → End-to-end test → Done** (ui-spec §6, ADR 0014, stories 27–28, 63,
88).

Everything here is in `Retreat/Retreat/Onboarding/`. The flow is presented as a
sheet off the main window, opened by the setup gate (ticket 0011) or by the menu
bar's "Finish setting up Retreat" entry, which now routes to `.onboarding` while
the status is setup-incomplete and to the window once it is not.

## The rule the whole surface exists to keep

**Nothing in onboarding can decide that setup is finished.** The flow asks the
daemon to run ADR 0014's end-to-end validation and renders the verdict; the
setup gate lifts when `EnforcementReadinessReport` — held by the *daemon* —
reports a passing, fresh check. `OnboardingModel` has no method that could lift
it, and there is no skip, no "continue anyway", and no disabled control that
hints at one. Two automated sweeps stand behind this: one drives every forward
call from a did-not-pass and asserts none of them moves the flow, and one reads
every sentence the surface can say and fails on `skip`/`later`/`ignore`/
`bypass`/`continue anyway`.

## Resumability is detection, not a stored index

`OnboardingResumption.step(approvals:hasProvenEnforcement:)` is a pure function
over what is true on this Mac right now:

| Detected | Step |
|---|---|
| Nothing has been asked of macOS yet | 1 · Welcome |
| Something asked for, not both approved | 2 · Install & authorize |
| Both approved, filter-content consent not granted | 2 · Install & authorize |
| Both approved and consent granted, nothing proven | 3 · End-to-end test |
| Both approved **and** the daemon holds a passing check | 4 · Done |

"Consent granted" is read from the daemon's
`readiness.filterConfigurationIsEnabled` — macOS holding the enabled filter
configuration is the observable trace of the "Would Like to Filter Network
Content" alert being answered Allow (macOS offers no direct API for it). A
passing end-to-end check outranks it: the check went through the real filter
path, which is proof enough, so a fully proven Mac never waits on the flag.
`begin()` awaits one consent read (only when both components are already
approved, so a fresh Mac asks nothing) before deriving the step, which is what
keeps the daemon-restart relaunch landing on step 3 rather than detouring
through the checklist.

The same function answers the App Map's "re-entered only if privileged
components are lost": there is no state in which a component that is no longer
approved yields step 3 or 4. While the flow is open the rule also runs live — a
component that stops being approved sends it back to step 2 **and discards the
earlier pass**, because a verdict established against components this Mac no
longer has does not describe this Mac.

Readiness is deliberately not durable (see `docs/enforcement/validation.md`), so
a re-launch lands on step 3 and proves the path again rather than inheriting
yesterday's verdict. That also absorbs the aged-out-validation case noted on
issue #26: a fully set-up Mac whose last check grew old re-enters at the test
step, runs it, and passes — nobody is walked back through the approvals.

## Step 2 · The approval hand-off

Three rows, because macOS asks for three things and they move independently:

| Row | Mechanism | Seam |
|---|---|---|
| System extension | `OSSystemExtensionRequest` (ticket 0005) | `SystemExtensionApproving` → `SystemExtensionActivator.observe(_:)` |
| Background item | `SMAppService` daemon registration (ticket 0003) | `BackgroundItemApproving` → `DaemonRegistration.state` |
| Filter-content consent | The daemon's first `NEFilterManager` save, over `DaemonOperation.armFilterConfiguration` | `FilterConsentChecking` → `readiness.filterConfigurationIsEnabled` |

### The consent alert belongs to this step

macOS's "Would Like to Filter Network Content" alert fires on the daemon's
first successful `saveToPreferences`, and that save used to happen wherever
the next arming attempt fell — in practice inside step 3's enforcement test,
which then failed with the alert still on screen (default button: Don't
Allow) and cost every fresh install one manual Try Again.

The save is now asked for the moment it *can* succeed: when the second
component approval lands, `OnboardingModel` calls the daemon's
`armFilterConfiguration` (a nudge to `FilterArmingCoordinator.reapplyArming()`
— a failed arm forgets its applied state, but nothing retried it until the
next condition change, and the extension approval landing is not a condition
change). So the alert arrives while the checklist, its choose-Allow note
(issue #93), and the third row's "Waiting for you to choose Allow…" are what
is behind it. The step advances only when the save completes, so the test
never runs against a consent still pending — and if a test is somehow on
screen stuck on `filterNotArmed` when the save lands, it re-runs itself
rather than waiting for Try Again.

The daemon replies to the nudge immediately with its current status rather
than holding the call open on the person's answer (the save can sit behind
the alert for minutes; the XPC deadline must not turn deliberation into a
transport failure). The app watches `filterConfigurationIsEnabled` on the
step's one-second cadence for the outcome.

**Don't Allow has no System Settings switch behind it.** The only way back is
another save attempt, which makes macOS show the alert again — so the help
disclosure offers "Ask again" while the consent is the one thing the step is
waiting on. Never on a timer: an automatic re-save cadence would be alert
spam. Like every control on this step, neither the row nor the button can
assert anything — only macOS holding the saved configuration flips the row.

The extension has a real observer, so its row flips the instant macOS answers.
`SMAppService` has no change notification, so the background item is polled
once a second while onboarding is on screen. Both are *live detection* in the
sense decision #4 means: a row flips because macOS granted an approval, never
because someone asserted they had done it. There is no "I've done it" control
anywhere on the step.

`installsAfterRestart` is treated as an obstacle rather than an approval. Until
the restart there is nothing on the network path, and a row reading "Approved"
would send someone into a test that cannot pass with no idea why.

The **recovery panel** appears inline under the rows — never a dialog over them
(the App Map gives this state "inline recovery paths only") and never in place
of the checklist, because the other component may still be moving while this one
is stuck. It names the likely cause, numbers the fix, and offers a deep link
plus "Try again". Detection keeps running behind it, so Try again is a
convenience rather than the mechanism. One panel at a time, in checklist order.

### Never a cause Retreat cannot attribute

Both mechanisms have a failure that *might* mean "the app is in the wrong place",
and Retreat used to read both of them that way: `OSSystemExtensionError`'s
`extensionNotFound` alongside `unsupportedParentBundleLocation`, and
`SMAppService`'s `notFound`. On the first real walkthrough all of that came out as
**"Retreat needs to be in your Applications folder"** on a Mac running
`/Applications/Retreat.app` — a numbered fix whose reader had already done it
(issue #55).

So `AppBundleLocation.isUnderApplications(_:)` is now the one answer to that
question, and every path to `appNotInApplications` consults it with the bundle it
is actually running from:

| macOS said | Retreat is outside `/Applications` | Retreat is in `/Applications` |
|---|---|---|
| `unsupportedParentBundleLocation` | `appNotInApplications` — move it | `unattributed(code:)` — the code, named, because the claim contradicts reality |
| `extensionNotFound` | `extensionNotFound(code:)` | `extensionNotFound(code:)` — it ships inside the app, so this is not about folders |
| `SMAppService.notFound` | `appNotInApplications` | `registrationNotFound` — no usable record of the background item |

None of the new panels attributes a cause. They say what macOS reported, with its
code, and stop — which is ui-spec §2 principle 2, and the reason the raw
`OSSystemExtensionError` code is now logged beside the classification rather than
discarded by it.

`registrationNotFound` also fixed a dead end: `requestApproval()` used to guard on
`state == .notRegistered`, so `notFound` — a Mac whose Background Task Management
holds no record of the daemon, or a stale one from an earlier install — was the one
state in which Retreat would never even *attempt* registration, which is the only
call that could create the record or return a real reason it cannot.

### "Try again" says that it ran

Detection never stops, so asking macOS again usually changes nothing, and
`apply()`'s equality guard meant nothing on screen moved — the button read as
broken. It now leaves an `ApprovalsRecheck` beat on the panel ("Checked just now —
macOS still reports the same thing"), which lingers six seconds and then fades. It
reports; it never asserts. Nothing there can flip a row: only macOS granting the
approval does that.

**The beat belongs to the panel, not to the rows.** Its first lifetime rule was
"a row moving clears it", which is honest in intent and was triggered by the
button's own re-request: `activate()` goes to `.requesting`, the observer hop is a
`Task`, so a tick after the press the row leaves `needsRecovery` for `waiting`,
the beat is erased, and macOS's failure returns the row to the same obstacle
moments later. Six seconds of linger came out as one runloop pass of grey text
(issue #59). So the lifetime is tied to the *identity* of the shown recovery —
`recheckSubject`, the `(component, obstacle)` the press belonged to — and exactly
three things end it:

- the component it was about becoming **approved**;
- a **different** recovery taking the panel's place (that beat would be describing
  a screen nobody is looking at);
- the linger running out, guarded by `recheckGeneration` so an earlier press's
  fade cannot clear a later press's beat.

A round trip that ends where it started — `needsRecovery` → `waiting` → the same
`needsRecovery` — is not one of them. `OnboardingFlowTests` pins that shape with
`DeferredSystemExtensionApproval`, a double with the real activator's *timing*:
the request is taken and answered on later turns, which the synchronous stubs
cannot reproduce and which is why nothing caught this.

Its rendering is part of the fix. At 11.5 pt `.secondary` over the amber recovery
surface it was reported as hard to read even before it flashed, so it is now
full-contrast text at the size of the numbered steps on its own amber card — the
treatment `DegradedHint` uses for a line that has to survive that surface — with
an `arrow.clockwise` mark. Deliberately never a checkmark: this is feedback that
Retreat *asked*, and a tick would read as an approval it cannot grant.

### The sheet fits or scrolls

The sheet is a fixed 580×560, and with a recovery panel the approvals step used to
overflow it: the footer was drawn half off the bottom edge with nothing to scroll.
Every step now lays itself out through `OnboardingStepLayout` — a scrolling body
with the title bar above it and, where a step has one, a footer pinned below where
content cannot push it out of the sheet. The rule is that **no state of any step
may render a control the sheet cannot show**. `OnboardingSheetLayoutTests` drives
that container through a real AppKit layout pass; what no test here does is
exercise the composed scene graph at every step and text size, which is case 15.

### The deep links

`SystemSettingsDestination` holds **one** pane identifier, because on macOS 15 —
the product's floor — both approvals live in one pane:

| Destination | URL |
|---|---|
| General ▸ Login Items & Extensions | `x-apple.systempreferences:com.apple.LoginItems-Settings.extension` |

The daemon is under the pane's per-app background section; the filter is behind
the ⓘ next to "Network Extensions". System extensions left Privacy & Security in
Sequoia ([Apple, HT120363](https://support.apple.com/en-us/120363)), and the copy
on every row and every recovery panel names that one pane and the row within it.

**The background section's name is macOS-version-dependent.** macOS 15 calls it
"Allow in the Background"; macOS 26 renamed it "App Background Activity" (Apple's
Login Items & Extensions guide, mtusr003, in its 15 and 26 editions — the pane
name, the deep-link identifier, and the Network Extensions ⓘ all survived the
rename). `SystemSettingsVocabulary` is the one place that knows this: every
sentence that names the section asks it for the running macOS's words, and the
copy sweeps read both vocabularies through its `sampleMajorVersions` so a rename
cannot hide in the version the tests didn't run on. This is issue #55's drift —
copy naming a pane that moved — one rename later.

**The where-to-look also sits on the waiting row itself**, as a hint line under
"Waiting for approval…" (the website-blocking hint also says macOS will ask for
a password, so the prompt reads as expected rather than as an escalation). It
first lived only behind "Approval not appearing?", and the first recorded
fresh-install walkthrough never opened that disclosure — the person spent the
System Settings trip scrolling instead. The disclosure keeps the fuller
sentence; the row carries the short form.

**What that pane contains is itself state-dependent, and the copy has to respect
it.** macOS lists a "Network Extensions" section in Login Items & Extensions only
once at least one network extension has been *registered*; on a Mac where none
ever has, the section is simply absent. So which panels may name it depends on
what macOS has been told:

| Panel | Is the row there? |
|---|---|
| A waiting row ("Waiting for approval in … ▸ Network Extensions") | Yes — the request exists, which is what put it there |
| `notAllowed` | Yes — macOS asked and was refused, so the extension is registered |
| `extensionNotFound` | **No, normally.** macOS says it could not find the extension to activate, so there is nothing registered to be listed |

That last row is issue #58: the steps opened with "press the ⓘ next to Network
Extensions and check what is listed for Retreat", which in that exact state is an
instruction with nothing to press it on. They now lead with the restart — the
actual remedy — and name the pane second, for the one thing a look there can
find: a **leftover from an earlier install**, which is also the only reason a
section would be listed at all. The step says that it may well not be there, so a
missing section reads as expected rather than as the reader having gone wrong.

**This is what issue #55 was, twice over.** Retreat used to hold three
identifiers and send the system extension to Privacy & Security — where, on
macOS 15, there is nothing about Retreat to find. The person on the first real
walkthrough scrolled the whole pane looking for something to allow. The two that
went with it are gone for stated reasons: Privacy & Security because the approval
is not there any more, and the `com.apple.ExtensionsPreferences?extensionPointIdentifier=…`
link into the Network Extensions sheet because Apple documents no URL for that
sheet (DTS, [forum thread 764604](https://developer.apple.com/forums/thread/764604))
and nobody has walked that macOS 13-era identifier on Sequoia. Retreat names the
sheet in its numbered steps rather than pretending to open it.

**The identifier is still not verified by an automated test, and cannot be.**
Nothing in a test process may open System Settings, and an identifier macOS no
longer recognises opens the app at whatever pane it was last on rather than
failing — so a test would pass on a link that goes nowhere useful. What *is*
tested: that it is a well-formed `x-apple.systempreferences:` URL, that the exact
identifier string is pinned, that the right destination — or **none** — is offered
for each obstacle, and that no sentence anywhere in onboarding still names Privacy
& Security. Walking it is case 4 below and step 3 of
`docs/enforcement/network-extension.md`.

An obstacle whose fix is not in System Settings — an app outside `/Applications`,
a restart — offers no pane at all, and the step's *persistent* footer goes quiet
with it. A button to the wrong pane is a wrong turn with a label on it.

## Step 3 · The end-to-end test

Runs on arrival with no button to press: ADR 0014 requires the proof, and asking
someone to press "start" on a mandatory check is ceremony. `DaemonEnforcementTest`
calls `validateEnforcement()` over XPC and reads
`EnforcementReadinessReport.activationRefusal(asOf:)`.

`EnforcementTestObstacle` keeps all five of ticket 0007's failures distinct,
where the activation flow's `ActivationRefusalCause` folds three of them
together. That is deliberate: at the moment of activation the outcome is the
same refusal either way, but onboarding is the one surface trying to get the
thing *fixed*, and "a VPN is carrying traffic around the filter" and "this Mac is
offline" have different fixes.

**ADR 0017 as amended (2026-07-25)** is presented rather than buried. The step
says, on every one of its states, that it needs the network *and that so does
starting a Commitment*, because the same check runs first every time — and that
a Commitment already running keeps going with or without a connection. An
offline Mac gets `networkUnavailable` named as offline rather than as something
Retreat did wrong.

A did-not-pass offers **Run test again**, and — only when the named cause points
at an approval — a quieter **Review approvals** that returns to step 2. Neither
is a way past the check.

## Step 4 · Done

Confirms readiness, repeats the pre-Commitment network caveat, and offers
launch-at-login: off by default, reading and writing
the same preference Settings does (`LaunchAtLoginPreference`, satisfied by
`SettingsModel`) so the two surfaces cannot disagree. There is no "start your
first Commitment" shortcut — activation is four deliberate beats reached from
the main window, and finishing setup is not the moment to hurry someone into an
irreversible decision.

## Manual verification checklist

**Most rows below are expectations, not records.** Every row without a
dated observation is derived from the code and its automated tests; replace
its Expected column with a dated observation once someone has run it. Rows
observed so far carry an **Observed** note inline, and the walkthrough notes
after the table record what the runs turned up beyond the rows themselves.

Cases 1–6 need the signed, un-sandboxed build: a system extension cannot be
installed and `SMAppService` cannot register without it. `Scripts/release.sh`
(ticket 0016) produces it; `docs/distribution.md` § Release checklist comes
first, and `docs/enforcement/network-extension.md` steps 1–5 are the
prerequisites. **Acceptance criterion "approval detection is live on a dev
machine" is case 1 and cannot be closed until that build exists.**

| # | Case | Steps | Expected |
|---|---|---|---|
| 1 | Live detection | On a fresh Mac, open Retreat from `/Applications`, reach step 2, and approve the extension in System Settings **without touching Retreat** | The row flips to "Approved" within a second; when both components are approved the third row goes to "Waiting for you to choose Allow…" and the consent alert appears **on this step**; Allow flips it to "Allowed" and the step advances to the test on its own. **Observed 2026-07-31** (macOS 15.7.7, build 1.0): rows flipped live with no press in Retreat, and the third row went to waiting the moment the second approval landed |
| 2 | Denied recovery | At the macOS approval prompt, let it time out or press Don't Allow | Step 2 replaces the checklist with the amber recovery panel naming the Allow button and MDM as causes; detection keeps running behind it |
| 3 | Recovery clears itself | With the recovery panel showing, grant the approval in System Settings | The panel disappears and the row flips, with no press on "Try again" |
| 4 | Deep links | Press "Open System Settings", then each recovery panel's button, having left System Settings on some *other* pane first | Every one lands on General ▸ Login Items & Extensions — the only pane Retreat names on macOS 15. An identifier macOS no longer knows opens the pane it was last on, which is why the previous pane matters (issue #55) |
| 5 | Not in `/Applications` | Run Retreat from `~/Downloads` and reach step 2 | The "needs to be in your Applications folder" panel, **no System Settings button anywhere on the step — including the persistent footer** — and no approval prompt from macOS |
| 6 | Restart-required | Install over an older approved extension so macOS reports `willCompleteAfterReboot` | The restart panel, and the flow does not advance to the test |
| 7 | Test passes | With both approvals granted, the consent alert answered Allow, and the daemon loaded, reach step 3 | Running state with the two log lines, then "Enforcement works." **on the first run — no consent alert over the test and no manual Try Again**; the setup gate on the main window behind it is gone |
| 8 | Offline is named | Disable networking, then reach step 3 (or press Run test again) | Did-not-pass, cause names being offline, retry offered, no way forward |
| 9 | VPN routes around it | With a VPN that bypasses the filter, run the test | Did-not-pass with the `connectionNotDropped` cause naming a VPN or proxy |
| 10 | Resume mid-flow | Quit at step 2, reopen | Onboarding resumes at step 2 with the rows in the state macOS is actually in — never at the welcome, never at Done |
| 11 | Revoked later | With setup finished, turn Retreat's background item off in System Settings, then open Retreat | The setup gate returns and onboarding resumes at step 2 |
| 12 | Aged-out check | Leave a set-up Retreat idle past the 120-second validation window, then use the gate | Onboarding opens at step 3 and passes — no walk back through the approvals |
| 13 | No skip | Try every control on every state of steps 2–4 | Nothing anywhere completes setup without a passing test; closing the sheet leaves the gate down |
| 14 | Launch at login | Turn the switch on at step 4, then check Settings | Settings shows it on; turning it off in System Settings and reopening Settings corrects it (ticket 0013's rule) |
| 15 | Nothing is clipped | Walk all four steps, with a recovery panel showing on step 2, at the default text size and at the largest accessibility text size | Every control is visible and clickable; the title bar and the step's footer stay put and the body scrolls under them. This is the case that would have caught issue #55's clipped footer |
| 16 | The "Try again" beat | With a recovery panel showing and nothing changed in System Settings, press "Try again" | A "Checked just now — macOS still reports the same thing" line appears under the button, **stays readable for about six seconds** — full-contrast text on its own amber card, not a grey flash — and then fades; no row changes, nothing is marked approved. This is issue #59, and it needs a real activation: the re-request's round trip through `waiting` is what erased the beat, and no stub reproduces it |
| 17 | A stale developer record | On a Mac whose Background Task Management holds a disabled record for this developer (`sfltool dumpbtm`), reach step 2 | The "macOS has no record of Retreat's background item" panel — never "move it to Applications" — and Retreat has *attempted* registration (a `notFound` state no longer blocks the attempt) |
| 18 | Quitting with the sheet open | With onboarding on screen, press ⌘Q; then repeat during an active Commitment | Retreat quits without ceremony; during a Commitment the story 57 confirmation appears over the sheet. See `docs/enforcement/lifecycle.md` cases 13–15 (issue #55, defect 8) |
| 19 | The not-found extension's steps are followable | Reach the "macOS couldn’t find Retreat’s system extension" panel, then follow its steps in order on that Mac | Step 1 is the restart and it is doable as written; step 2's look at Login Items & Extensions survives the section being **absent**, which is the normal case (issue #58). Nothing in the panel asks for a row that is not on screen |
| 20 | The beat over a real round trip | With a recovery panel showing, press "Try again" and watch the checklist row as well as the beat | The row may flicker to "watching…" and come back to "Needs a hand" — and the beat stays put through it. A beat that vanishes as the row moves is issue #59 returning |
| 21 | The consent alert lands on step 2 | On a fresh Mac, sit on step 2 and grant both System Settings approvals | The "Would Like to Filter Network Content" alert appears while the checklist is still on screen — before the step advances, never over the test — with the choose-Allow note and the waiting row visible behind it. **Observed 2026-07-31** (macOS 15.7.7, build 1.0): on the second run, after the stale-record detour described in the walkthrough notes; setup completed with no manual Try Again, which also covers case 7's no-consent-alert-over-the-test half |
| 22 | Don't Allow, then Ask again | At the consent alert, press Don't Allow; open "Approval not appearing?" and press "Ask again" | The third row stays at "Waiting for you to choose Allow…" — nothing pretends the consent happened — and Ask again makes macOS show the alert once more; Allow this time flips the row and the step advances |
| 23 | Quit while the alert is up | Quit Retreat with the consent alert unanswered — answering it or not — and reopen | Onboarding resumes at step 2 with the first two rows approved and the consent row reflecting what actually happened: "Allowed" after an Allow, waiting again (with a fresh ask) otherwise. Never at step 3 with the alert pending |

### What the 2026-07-31 walkthrough found

The first run of the consent hand-off (macOS 15.7.7, build 1.0, after a full
uninstall and restart) surfaced two hazards worth knowing before trusting a
failed run:

- **A Background Task Management record can say enabled while launchd holds
  no job at all.** The background-protection row read Approved, yet no
  `RetreatDaemon` ever spawned: XPC answered "Couldn't communicate with a
  helper application", and the consent row waited forever on a save nobody
  was alive to attempt. Toggling Retreat off and on in Login Items &
  Extensions flipped the record without re-bootstrapping the job; only
  `sfltool resetbtm` plus a restart cleared it. The likely seeding: the
  previous day's crash reports show the daemon dying at spawn with
  `SIGKILL (Code Signature Invalid) — Launch Constraint Violation`
  (`dyld_path_missing`), the shape of an app bundle being replaced under a
  live registration during development. This is case 17's territory with a
  different face — the panel never showed, because `SMAppService` honestly
  reported enabled. The consent path currently has no way to say "the
  daemon isn't answering"; see Seams left.
- **A DerivedData debug build can impersonate the install.** With a debug
  Retreat running, opening `/Applications/Retreat.app` merely fronts the
  running instance (same bundle identifier) — the walkthrough spent ten
  minutes on a copy that honestly reported `appNotInApplications` while the
  tester believed they had launched the install. Before reading any row as
  a failure, verify the running bundle:
  `lsappinfo info -only bundlepath Retreat`.

## Seams left

- **The consent row cannot say "nothing is answering."** The arm request
  needs the daemon, and a daemon macOS reports enabled but never starts
  leaves the row at "Waiting for you to choose Allow…" — attributing to the
  alert what is a background-item failure. Step 3's
  `daemonApprovedButNotRunning` machinery — the named cause and the
  evidence-gated re-bootstrap (issue #93) — is unreachable from step 2, so
  the one surface that used to diagnose this state no longer gets the
  chance. Observed on the 2026-07-31 walkthrough (notes above). The fix is
  probably the same evidence gate on the consent path: an arm request that
  cannot reach the daemon, with the background item reading approved,
  should try the re-bootstrap once and then say what it found.
- **The `x-apple.systempreferences:` identifier** is unverified until case 4 is
  walked (see above). One identifier now instead of three, and the last time this
  seam was left open it rotted into issue #55 — Retreat sending people to a pane
  with nothing about Retreat in it. Walk it on the next real Mac.
- **The composed sheet is exercised by nobody.** Cases 15 and 18 are the coverage
  for "no control outside the sheet" and "an open sheet does not block a quit";
  automated tests reach the layout container and the one line of AppKit
  respectively, not the scene graph they sit in. That gap is how both defects
  shipped.
- **The Try-again beat's *legibility* is a judgement no test makes.** Its lifetime
  is pinned in `OnboardingFlowTests` and its words in the copy sweeps; that it can
  be read on the amber surface within the six seconds it has is cases 16 and 20 and
  the "with the Try-again beat" preview. Issue #59 was half a timing defect and
  half a contrast one, and only the first half has a test behind it.
- **`BackgroundItemApprovalSource` remembers a refused `register()`** because
  `SMAppService.status` reports `notRegistered` afterwards, which is
  indistinguishable from never having asked. If issue #8's privileged-state work
  gives registration a richer report, this can go.
- **Onboarding is opened by hand, never pushed.** A component lost while Retreat
  is open puts the setup gate back on the window; it does not throw the sheet in
  front of what someone was doing. Given the aged-out-validation churn noted on
  issue #26, auto-presenting would pop a window every two idle minutes.
