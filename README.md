# Retreat

Retreat helps Mac users deliberately make distracting Websites unavailable for
a chosen period of time. You pick Websites (or Groups of them) and a duration
up to 24 hours; Retreat blocks them system-wide — every browser, every app —
until the End Time. Once a **Commitment** starts it can only be made stricter:
more Websites, more time, never less, and never ended early. That one-way rule
is the product, and everything in this repo is arranged to keep it true even
against the person who set it up.

MIT licensed. macOS 15+. Distributed directly (signed + notarized DMG), not
through the App Store.

## How it works

Three processes, with a deliberate authority split (ADR 0013 — the UI
commands, the daemon decides):

| Component | What it is | What it holds |
|---|---|---|
| `Retreat.app` | The SwiftUI app: main window, menu bar extra, Settings, onboarding | No Commitment authority at all — it renders `DaemonStatus` and sends requests |
| `RetreatDaemon` | A root `launchd` daemon (SMAppService) | The sole authority: Commitment state, durable records, timing, filter arming, the uninstall refusal |
| `com.redspring.Retreat.filter.systemextension` | A firewall-grade `NEFilterDataProvider` (the `RetreatFilter` target) | Enforcement: drops flows attributed to the Scope; keeps no history |

The logic lives in the `RetreatCore` Swift package so `swift test` proves it
without signed binaries:

- **`RetreatCore`** — domain model (Website, Group, Commitment, Scope), I/O-free
- **`RetreatStorage`** — the app-side collection store (atomic JSON)
- **`RetreatIPC`** — the XPC vocabulary both sides share; linked by presentation processes
- **`RetreatAuthority`** — the daemon's state machine, clock, durable-state ladder, health machine, validator; linked only by the daemon
- **`RetreatFiltering`** — the filter's decision rules (evidence-bounded attribution); linked by the extension

Start reading at `CONTEXT.md` (the canonical glossary), then `docs/adr/` (19
decision records — the "why" for everything), `docs/design/ui-spec.md`, and
the enforcement docs under `docs/enforcement/`.

## Building and testing

```sh
# What CI runs (signs nothing):
xcodebuild -project Retreat/Retreat.xcodeproj -scheme Retreat \
  -destination 'platform=macOS' -skip-testing:RetreatUITests \
  CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" test

# The package suites:
cd RetreatCore && swift test
```

- **Dev daemon loop:** `./Scripts/dev-daemon.sh build`, then
  `sudo ./Scripts/dev-daemon.sh load` / `status` / `validate` / `unload`.
- **Release pipeline:** `./Scripts/release.sh` (archive → re-sign inside-out →
  DMG → notarize → staple). See `docs/distribution.md`; profiles and
  credentials it needs are documented in the script header and `Signing/README.md`.
- **Toolchain gotchas** (these have burned every agent that ignored them):
  - CI's Xcode ignores `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`. Every
    UI-target type and test suite states `@MainActor` explicitly. Reproduce
    CI's view locally with `SWIFT_DEFAULT_ACTOR_ISOLATION=nonisolated`.
  - That setting belongs on the `Retreat` **and** `RetreatTests` targets, and
    both carry it. A default isolation that reaches only one of them compiles
    and links clean and then crashes the test host: the test bundle links
    against the app module, so flipping the flag rebuilds the app under the
    other default while the bundle's own objects are treated as up to date and
    merely relinked. Their witness tables and async function pointers are
    shaped for the module that is gone, and the first conformance the host
    dispatches through takes the process down — every test that had not
    finished is reported failed at 0.000 seconds, with no compile error to read
    (issue #54). The same seam is why `DaemonEnforcementReadinessChecker` states
    `nonisolated` (see its comment).
  - swift-testing on this toolchain can mis-evaluate `#expect` through optional
    chaining — unwrap with `try #require` first.
  - The app entry point is `main.swift` (no `@main`); unit tests run under a
    bare `TestHostApp`, so **nothing automated exercises the composed scene
    graph** — actually launch the app after composition changes.

## Rules that bind all code (human or agent)

1. **Canonical language, everywhere** — code, tests, copy, PR text. The terms
   are Website, Group, Commitment, Scope, End Time, Degraded; `CONTEXT.md`
   lists the rejected synonyms. Copy lives in `*Copy` enums so sweep tests can
   read every sentence.
2. **No weakening verbs exist.** Not disabled, not hidden — *absent*. There is
   no API, XPC operation, UI control, or script path that stops, pauses,
   shortens, or shrinks an active Commitment. Enumeration tests
   (`DaemonOperation`, `StrengthenVerb`, …) enforce this by construction;
   don't add a gated exception where a missing method will do.
3. **Honesty over optimism.** Status language reflects evidence ("can't
   verify", never "failed"/"off"); stubs default to *not proven*; `nil` from
   the daemon means "no answer", which refuses rather than permits (except
   where failing open is the deliberate, documented choice — see ADR 0018).
4. **Some questions are deliberately open.** Issues **#1, #8, #9, #14** are
   upstream decisions no PR may resolve. Build behind seams they can harden;
   escalate if a change forces the decision.

## Agent-driven development

This repo was built (tickets 0001–0016) almost entirely by an autonomous agent
loop, and it's set up to continue that way. **Durable state lives in GitHub
Issues, never in anyone's chat context** — any session, human or agent, can
pick up from the issues alone.

### The moving parts

- **The epic and index:** issue #15 is the product spec (stories, decisions);
  issue #16 is the ticket index and shared context-loading instructions.
- **Tickets** are `ready-for-agent` issues, fully specified: context to load,
  scope of work, acceptance criteria. Dependencies are tracked as GitHub issue
  blockers; a ticket is *frontier* when it's open, unblocked, and unassigned.
- **The skill:** `.claude/skills/work-frontier/SKILL.md` defines one loop
  iteration — tend open PRs first (fix CI, address reviews, merge through the
  gate), then claim at most one frontier ticket and dispatch it.
- **The loop:** in Claude Code, run `/loop /work-frontier`. The session
  self-paces: it dispatches an implementation subagent per ticket, reviews the
  resulting PR, merges through the gate, and continues until everything left
  needs a human — then stops and tells you exactly what it's waiting on.

### The author / reviewer split

Implementation subagents run on **Opus** in isolated worktrees, one ticket per
agent, fresh context each time. The loop session itself runs on a stronger
model and does the **independent review** of every PR — it never implements
tickets in its own context and the implementer never reviews its own work.
Keep that split if you run the loop yourself.

### The merge gate

A PR merges (`gh pr merge N --rebase` — always rebase, never a merge commit)
only when **all** of:

1. CI is green;
2. the independent review found nothing blocking;
3. no unresolved `needs-human` condition gates an acceptance criterion.

Manual checklist items that *don't* gate a criterion (hardware verification,
signed-build walkthroughs, screenshots) don't hold the merge — they're
restated on the ticket's issue so a human can verify on `main` later. Only the
loop session merges; implementation agents never do. Nobody pushes to `main`
directly; update a PR branch by rebasing onto main and force-pushing with
`--force-with-lease`.

### Honest escalation

When acceptance criteria need a human (System Settings approvals, signing
assets, physical hardware, an open upstream decision), agents do the
machine-verifiable part, write the remaining steps as a manual checklist in
the relevant `docs/` file, apply the **`needs-human`** label, and say so
plainly. Claiming verification that didn't happen is the one unforgivable sin
here. The accumulated manual checklists live in `docs/enforcement/*.md`,
`docs/design/*.md`, and `docs/distribution.md`.

### Working in this repo yourself

- **To run the build loop:** open Claude Code in the repo and run
  `/loop /work-frontier`. Watch the iteration reports; the loop escalates
  anything that needs you and stops when the frontier is empty.
- **To add work:** write a ticket the way #17–#32 are written (context to
  load, scope, acceptance criteria), label it `ready-for-agent`, wire its
  blockers, and add it to index #16. Vague tickets produce vague PRs.
- **To fix a bug:** file an issue with evidence first (a `sample` output, a
  failing test, a transcript), then either label it for the loop or dispatch a
  single fix agent against it. See issues #49/#52 for the shape.
- **To develop manually:** the same rules apply to you as to the agents —
  branch, PR, CI green, an independent review (ask the loop session or a
  fresh agent to review; don't self-merge unreviewed), canonical language,
  no weakening verbs, and escalate rather than resolve #1/#8/#9/#14.
- **Design references:** the Claude Design wireframes are fetched via the
  DesignSync MCP tool, which implementation subagents don't have — whoever
  dispatches an agent saves local copies and passes file paths in the brief.
- **Primitive (`prim`) is disabled in this repo** (see `AGENTS.md`). Lasting
  decisions go in GitHub issues and `docs/adr/`; amend an ADR by PR when a
  decision changes (see ADR 0017's carve-out for the pattern).

### Anatomy of a dispatch

When the loop (or you) dispatches an implementation agent, the brief always
carries: the issue number and instruction to read #16 plus the ticket's named
context; local wireframe paths; the merged-context notes an agent can't infer
from code (which seams earlier tickets left for this one); the hard
constraints above; the CI command; and the escalation rule. The agent
branches `ticket/NNNN-slug`, opens a PR with `Closes #N`, and comments
hand-off notes on the issue for whoever comes next.

## Where things stand

All 16 v1 tickets are merged. What remains is human verification — the signed
build walkthroughs and manual checklists indexed from `docs/distribution.md` —
plus whatever those surface (filed as issues, fixed through the same loop).
