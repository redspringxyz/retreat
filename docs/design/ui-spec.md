# Retreat v1 — User Interface Specification

**Audience:** Design (wireframes and comps).
**Sources:** ADRs 0001–0019 (`docs/adr/`), the domain glossary (`CONTEXT.md`), and [issue #15](https://github.com/redspringxyz/retreat/issues/15). The ADRs remain the decision record; where this document and an ADR disagree, the ADR wins.
**Platform:** Native macOS 15+ app (SwiftUI-era conventions). Main window + menu bar extra + system notifications. No web views, no cross-platform styling.

---

## 1. What Retreat is

Retreat helps a Mac user deliberately make distracting Websites unavailable for a chosen period of time. The user maintains one local collection of Websites, optionally organized into Groups, and activates one **Commitment**: a finite, irreversible period during which the chosen Websites are blocked system-wide. Once active, a Commitment can only be made *stricter* — it can never be stopped early, shortened, or reduced.

The UI's job is to make that promise **understandable before activation and truthful afterward**. The UI is a presentation and command surface only; a privileged daemon enforces the Commitment even if the app is quit, the user logs out, or the Mac restarts (ADR 0013).

## 2. Design principles (derived from the ADRs)

1. **Deliberate, never accidental.** Activation is irreversible, so the path to it must be unhurried and explicit: full Scope preview, projected End Time, and a distinct confirmation step (ADR 0004, 0005). No one-click activation from anywhere.
2. **Honest status, always.** Retreat never claims protection it hasn't verified. Failed validation refuses activation with an explanation; unverifiable enforcement is shown prominently as **Degraded** (ADR 0014, 0018). Status language reflects evidence, not optimism.
3. **Strictness is the only direction.** Every affordance on an active Commitment either inspects it or strengthens it. There is no pause, cancel, shrink, exception, or emergency-release control anywhere in the UI — not even disabled/greyed ones (ADR 0004).
4. **No gamification, no surveillance.** No streaks, stats, time-saved claims, blocked-attempt counts, or history views. Retreat is a commitment tool, not a behavior tracker (ADR 0011). Celebration on expiry, if any, is minimal and stateless.
5. **Calm, not punitive.** The user chose this. Tone is respectful and matter-of-fact — a trusted safe, not a nagging parent (ADR 0007).
6. **One consistent truth.** Main window and menu bar always show the same single active Commitment and the same health state (ADR 0006, 0013).
7. **Boundaries stated plainly.** Retreat resists casual and moderately technical bypass during normal macOS operation; it does not claim invincibility against Recovery Mode, MDM, or reinstalling macOS. The UI says so where relevant rather than implying more (ADR 0001).

## 3. Canonical language

Product copy must use these terms exactly (see `CONTEXT.md` for full definitions):

| Use | Never use |
|---|---|
| Website | domain rule, entry, site rule |
| Group | tag, category, block list |
| Commitment | block, lock, focus session, timer |
| Scope | snapshot, selection, block list |
| End Time | deadline, timer, expiry time |
| Degraded | failed, disabled, broken, inactive |
| All Websites | everything, empty selection |

Additional copy rules:

- **End Time is a projection**, not a fixed instant. It can move *later* after the Mac is powered off (powered-off time doesn't consume the duration). Anywhere End Time appears, the presentation must accommodate "projected" framing (ADR 0015).
- Never present Degraded as "off" or "failed" — enforcement may still be partially or fully working; Retreat just can't verify it.
- Avoid moralizing ("stay strong!", "you got this") and avoid punishment framing ("locked out", "no escape").

## 4. Surfaces inventory

| Surface | Purpose |
|---|---|
| **Onboarding flow** | Install/authorize privileged components; run the end-to-end enforcement test; gate first Commitment |
| **Main window** | Manage Websites and Groups; start a Commitment; inspect/strengthen an active one; settings |
| **Menu bar extra** | At-a-glance status; quick entry points; optional launch-at-login (off by default) |
| **System notifications** | Exactly one on Degraded transition; optionally one on expiry |
| **Dialogs/confirmations** | Enumerated in §10 — each is load-bearing per an ADR |

There are **no custom browser block pages** (ADR 0002). Blocked connections fail at the system level; Retreat's own surfaces are where the user finds out why. Design the status surfaces knowing they carry that explanatory burden.

## 5. Global states

The UI reflects one product-level state machine. Every surface must be designed for all of these:

1. **Setup incomplete** — onboarding not finished or end-to-end test not passed. Commitments cannot be started (ADR 0014).
2. **Idle (armed)** — Retreat is open, filter armed and validated, no active Commitment. Collection editing and Commitment starting available.
3. **Active — Healthy** — one Commitment running, enforcement verified. Collection remains editable (edits affect future Commitments only).
4. **Active — Degraded** — Commitment running but Retreat cannot verify full enforcement. Prominent, persistent, honest; recovery retries continue until End Time (ADR 0018).
5. **Expired (just ended)** — brief transitional acknowledgment, then back to Idle. No stats, no streaks.

Additionally, a **validation-failed** condition can occur when trying to start a Commitment (§8) — activation is refused, with explanation.

## 6. Onboarding

**Goal:** the user cannot reach their first Commitment until the *real* enforcement path is proven (ADR 0014). Onboarding is a linear, resumable flow.

Steps to design:

1. **Welcome / what Retreat is.** One screen: the Commitment concept, the one-way rule, and the resistance boundary in plain language ("Retreat resists workarounds during normal use of your Mac. It does not survive erasing macOS, Recovery Mode, or device management.") — honesty up front (ADR 0001).
2. **Install & authorize privileged components.** Retreat is directly distributed (ADR 0008) and needs the user to approve a system extension and background item in System Settings. Design for the macOS approval hand-off: clear instructions, live detection of approval state, a stuck/denied recovery path. This is the highest-friction moment of the product; treat it as a first-class design problem.
3. **End-to-end enforcement test.** Retreat temporarily blocks a controlled test domain and verifies the real filter path drops the connection. Design running / success / failure states. Failure must be honest, name the likely cause when known (e.g., extension not approved, incompatible network path), and offer retry — never a "skip" (ADR 0014).
4. **Done.** Confirms readiness; hands off to the main window in Idle state. Optionally surface the menu-bar launch-at-login preference here — default **off** (ADR 0013).

Onboarding needs an internet connection only for the test step; the rest of the product runs offline (ADR 0017).

## 7. Main window — Websites & Groups

One collection of Websites; Groups are labels over it, not separate lists (ADR 0003). Suggested structure: a sidebar of Groups (with **All Websites** pinned at top) over a single Website list, but layout is design's call.

### Adding a Website

- Input accepts a bare domain, a full URL, or a `www.` hostname.
- **Visible normalization** (ADR 0002): pasting `https://www.reddit.com/r/all` visibly resolves to `reddit.com` *before* saving, with the transformation shown (not silent). The user must be able to see what happened and why.
- **Intentional subdomain preserved:** typing/pasting `old.reddit.com` offers a choice — keep `old.reddit.com` (narrow) or use `reddit.com` (registrable domain, the default suggestion). Retreat never silently broadens or narrows.
- Communicate matching semantics at the point of entry: a Website covers the domain **and all its subdomains**; a narrow subdomain covers only itself and below.
- Duplicates: a Website is a unique domain; re-adding an existing one should select/highlight it, not error harshly.

### Group membership

- A Website belongs to zero, one, or many Groups. Design a fast assignment interaction (in-row tokens, popover, drag to sidebar — design's choice).
- Ungrouped Websites are first-class: they are always included in **All Websites** (ADR 0003).

### Deleting things

- **Delete Group:** confirmation removes the classification only, by default. It contains an **unchecked** opt-in checkbox: "Also delete N Websites that belong only to this Group." Websites shared with another Group always survive and the dialog should make that legible (ADR 0003).
- **Delete Website while it's in an active Scope:** the confirmation must state that the domain **remains blocked until the End Time** — deletion edits the collection, not the Commitment (ADR 0005).
- Edits during an active Commitment are allowed and affect **future Commitments only**; the collection UI should carry a light persistent hint of this while a Commitment is active.

## 8. Starting a Commitment

A deliberate, multi-beat flow — a sheet or dedicated view, not an inline button (ADR 0004, 0005).

**Beat 1 — Choose what.** Select one or more Groups (union semantics: a Website is included if it's in *any* selected Group) **or** the explicit **All Websites** choice. An empty selection is not a valid state and must not be renderable — All Websites is a positive, explicit option, never the implicit meaning of "nothing selected" (ADR 0003).

**Beat 2 — Choose how long.** Duration only (presets plus custom; granularity is design's call). Maximum 24 hours (ADR 0004). No calendar end-times, no scheduling, no recurring options (out of scope).

**Beat 3 — Preview.** Before confirmation the user sees, concretely:

- The resolved **Scope**: the actual list of Websites that will be blocked (resolved from Groups *now* — this is the snapshot, ADR 0005).
- The projected **End Time**, with the powered-off caveat available ("Time while your Mac is shut down doesn't count, so the End Time can move later," ADR 0015).
- The one-way rules: can't stop early, can't shorten, can't remove Websites; *can* add Websites/Groups and extend up to 24h from activation.
- Current **enforcement readiness** (the pre-activation validation result).

**Beat 4 — Deliberate confirmation.** A distinct, considered final action. Design for intentionality (e.g., hold-to-confirm, type-to-confirm, or a deliberate two-step — design explores; a plain default-focused "OK" button is not enough).

**Validation failure:** if the pre-activation enforcement check fails, activation is **refused** — not offered with a warning. The refusal state explains what failed honestly and offers retry (ADR 0014, issue #15 story 26).

**While a Commitment is already active,** every "start" entry point becomes a **strengthen** entry point (§9) — there is never a path that appears to create a second Commitment (ADR 0006).

## 9. Active Commitment — status & strengthening

The main window's centerpiece while a Commitment runs.

**Status shows:**

- Health: **Active** (verified) or **Degraded** (cannot verify — see §11).
- Remaining duration and projected **End Time**. After a restart the projection may have moved later; the UI updates and can briefly explain why (ADR 0015).
- The full **Scope** (inspectable list of blocked Websites, including any strengthening additions).
- Time of original activation and the 24-hour extension boundary.

**Strengthen — the only verbs:**

1. **Add Websites** — add a new or existing Website directly to the active Scope (explicit action, with confirmation that this is irreversible until End Time).
2. **Add Groups** — resolved to concrete Websites at the moment of strengthening (a new Scope generation; strict superset of the old, ADR 0005).
3. **Extend End Time** — only later, and only within 24 hours of *original activation*. The UI must show the hard boundary; when the boundary is reached, extension is unavailable *with the reason shown*, not mysteriously missing (ADR 0004).

**Absent by design:** stop, pause, shorten, remove, exceptions, emergency release. Do not design disabled versions of these controls — they don't exist (ADR 0004).

**Expiry:** the Commitment ends automatically. Keep the moment quiet — a brief acknowledgment and return to Idle. No summary stats, no streaks, no "you saved X hours" (ADR 0011).

## 10. Dialogs & confirmations (enumerated)

Each of these is required by an ADR and must be designed:

| Dialog | Requirement |
|---|---|
| Activate Commitment | Deliberate confirmation after full preview (§8, ADR 0004/0005) |
| Strengthen: add Website/Group to active Scope | Confirms irreversibility until End Time (ADR 0005) |
| Extend End Time | Shows new projected End Time and the 24h activation boundary (ADR 0004) |
| Quit Retreat during active Commitment | Must state clearly: enforcement continues until the End Time; reopening restores status (ADR 0013) |
| Delete Group | Default = classification only; unchecked opt-in to delete exclusive Websites; shared Websites survive (ADR 0003) |
| Delete Website in active Scope | States the domain stays blocked until End Time (ADR 0005) |
| Update available during Commitment | Update is downloaded/staged but installs only after expiry (ADR 0016) |
| Install staged update after expiry | The Commitment has ended; the person confirms before components are replaced and Retreat restarts. Never automatic (ADR 0016, ticket 0015) |
| Uninstall refused during a Commitment | Retreat will not remove its enforcement components while a Commitment runs, and says when removal becomes available — the End Time, with the powered-off caveat (ADR 0001, story 61, ticket 0016) |
| Uninstall Retreat — confirmation | Names what goes: the content filter, the background components, and the Websites and Groups. Default button is Cancel (ticket 0016) |
| Uninstall Retreat — what happened | Lists each component that came off and each that did not, hands over the one command that needs an administrator, and guides moving Retreat to the Trash (ticket 0016) |

## 11. Degraded state

When Retreat cannot verify that the full Scope is enforced (state corruption it's recovering from, a failed network-path revalidation after a VPN change, or fail-open as last resort — ADR 0018):

- **Prominent** in both main window and menu bar — a clearly distinct visual state, not a subtle badge.
- **Honest**: Retreat stops claiming healthy protection. Copy pattern: "Retreat can't currently verify that all Websites in your Commitment are blocked. It will keep trying until the End Time."
- **Exactly one system notification** on the transition into Degraded. No repeats, no escalation (ADR 0018).
- **No user action required or offered** for recovery — retries are automatic through the End Time. If there is a legitimately helpful user step (e.g., a VPN config just changed), it may be *mentioned*, but Degraded must never become a lever to weaken the Commitment.
- **Return to healthy only after verification** — the healthy state reflects evidence, with no optimistic early flip.

VPN note: Retreat doesn't ban VPNs. Path changes trigger revalidation; only a *failed* revalidation enters Degraded. No proactive VPN warnings while things verify fine.

## 12. Menu bar extra

- Optional launch at login — **off by default**; the preference affects visibility/convenience only, never enforcement, and settings copy must say so (ADR 0013).
- Shows the same single truth as the main window: Idle / Active (remaining time) / Degraded.
- Quick actions: open main window; start a Commitment (routes into the full deliberate flow — no quick-activate shortcut that skips preview/confirmation); when active, view status / strengthen.
- The menu bar icon should legibly distinguish Idle vs. Active vs. Degraded at a glance.

## 13. Settings

Deliberately small:

- Menu bar: show menu bar extra; launch at login (default off, "affects visibility only" framing).
- Updates: automatic check toggle; note that installs are deferred during an active Commitment (ADR 0016).
- About: version, MIT License, link to source (ADR 0019). No accounts, no sync, no payment surfaces of any kind (ADR 0012, 0019).
- About also carries the supported **Uninstall Retreat…** action (ADR 0001, ticket 0016). It is not a fourth Settings section: the list of three is closed on purpose, and About is where a person looks for what this app is and how to be rid of it. During a Commitment the action is offered and *refused* with a reason — never hidden, because a control that vanishes teaches nothing about the boundary Retreat is keeping.

## 14. Notifications

| Event | Behavior |
|---|---|
| Commitment became Degraded | Exactly one notification (ADR 0018) |
| Commitment expired | Optional, single, quiet — design may propose |

Nothing else. No progress notifications, no encouragement, no blocked-attempt alerts (which would require history Retreat doesn't keep, ADR 0011).

## 15. Explicitly out of scope for design

- Custom block pages or any in-browser surface (ADR 0002).
- History, statistics, streaks, charts, "time saved," blocked-attempt logs (ADR 0011).
- Pause/break/allowance/exception/emergency-release controls in any form (ADR 0004).
- Scheduling: future starts, recurrence, calendar End Times, multiple Commitments (ADR 0006, 0015).
- Accounts, sync, sharing, accountability partners, parental controls (ADR 0007, 0012).
- Payment, trial, or licensing UI (ADR 0019).
- iOS/iPadOS or non-Mac form factors.

## 16. Open questions for design

1. **Deliberate confirmation mechanics** — what makes activation feel weighty without feeling gimmicky (hold-to-confirm, type a word, two-step)?
2. **Degraded visual language** — distinct from both healthy-active and error/failure; honest without being alarming.
3. **End-Time-as-projection presentation** — how to show a time that can move later without undermining trust in it.
4. **Onboarding's System Settings hand-off** — guiding users through extension approval, including the denied/stuck path.
5. **Group assignment interaction** — fastest natural pattern for many-to-many membership in a Mac list UI.
6. **Menu bar iconography** — three-state legibility (Idle / Active / Degraded) at menu-bar size, light and dark.
7. **Expiry moment** — acknowledging completion respectfully with zero gamification.

## 17. Manual verification checklist — the main window under live status churn

**Nothing below has been observed yet. This is the checklist, not a record.**
Every row is an expectation derived from the code and its automated tests.
Replace the Expected column with observations — dated — once someone has run it.

Every case needs a **running daemon**, and that is the whole point of the
section. Each of these dialogs is driven by an optional the view model clears at
the moment the dialog is answered, and each is presented from the same scene as
the enforcement ribbon. In previews and tests nothing else invalidates that
scene while a dialog is closing; with a daemon attached, `DaemonStatus` pushes
arrive continuously, and one landing between "the model cleared the optional"
and "the sheet finished dismissing" makes SwiftUI evaluate the sheet's body once
more over nil. That is issue #72 — `EXC_BREAKPOINT` in
`BindingOperations.ForceUnwrapping.get`, on the first live walkthrough, from
adding a Website. `StagedPresentation` and its unit tests pin the binding that
body is handed; **the re-evaluation itself is only provable in the composed
scene graph, which nothing automated here assembles.** These cases are that
coverage.

Cases 9 and 10 are the same lesson about a different property. The main window's
minimum size is computed from whatever the status header currently is, and the
first live Degraded state made that window 3327pt tall and unshrinkable
(issue #81) — the second defect, after #72, that only appeared once a daemon was
pushing real status. `MainWindowGeometryTests` now measures the composed window's
minimum in all four status states, so what is left to a person is the live
window: how it opens, how it resizes, and what happens when the status changes
underneath it.

| # | Case | Steps | Expected |
|---|---|---|---|
| 1 | Add a Website, repeatedly | With the daemon running and Retreat Idle, add ten Websites in a row, pressing Add Website the instant the sheet appears | Every one lands, the sheet closes each time, and Retreat does not crash. This is the exact repro on issue #72 |
| 2 | Add a Website during a Commitment | Start a Commitment, then add several Websites from the same window | Same as case 1, with the edit hint staying put. Active status pushes are the most frequent, so this is the harshest version of case 1 |
| 3 | The subdomain choice, changed late | Add `old.reddit.com`, switch between the two candidates several times, then confirm | The card and the explanation follow every switch; the Website saved is the one selected at the press |
| 4 | Cancel the add sheet | Open the add sheet and press Cancel (and again with Escape) | The sheet closes, nothing is saved, and the draft field keeps what was typed |
| 5 | Delete Group with the opt-in toggled late | Open Delete Group, toggle the opt-in on and off a few times, then confirm | The dialog's paragraph changes with every toggle, and what is deleted matches the state at the press |
| 6 | Delete Website in an active Scope | With a Commitment running, remove a Website the Scope covers | The stays-blocked warning appears, and confirming closes the dialog without a crash |
| 7 | Rename a Group | Rename a Group from the sidebar context menu, then rename it again immediately | Both renames land; Cancel leaves the name alone |
| 8 | Answer a dialog while the status is moving | Time a confirm to land within a second of a status transition — an expiry, or a `dev-daemon.sh` push into Degraded | The dialog closes, the action lands once, and the ribbon or status card updates behind it. A crash here is issue #72 returning |
| 9 | Window geometry in each status state | Open the window in each of the four states in turn — Idle, a Commitment running, the expiry acknowledgment, and Degraded with no Commitment — and in each one drag the bottom-right corner as small as it will go | The window opens at its remembered size, well inside the screen, and shrinks to roughly 820 × (520 + the header): about 520pt tall in Idle, 625 in Degraded, 767 with a Commitment running. No state opens taller than the screen or refuses to shrink. This is issue #81 |
| 10 | The Degraded header arriving under a small window | Shrink the window to its minimum in Idle, then push the daemon into `degraded(pathUnverified)` with nothing running | The window grows by the header's height — about 100pt — and no more, and the whole Degraded banner is legible without scrolling. `.windowResizability(.contentMinSize)` is what guarantees the state cannot be squashed out of sight (ADR 0018, § 11) |
