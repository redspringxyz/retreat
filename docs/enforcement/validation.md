# End-to-end enforcement validation

Ticket 0007 (issue #23). The one component that proves Retreat's *real* filter
path drops a controlled domain — not a simulation, not a self-report from a
component about itself.

It answers the same question in three places:

| Where | Caller | Ticket |
|---|---|---|
| Onboarding's end-to-end test step | `validateEnforcement()` over XPC | 0012 |
| The pre-activation readiness check | `DaemonEnforcementReadinessChecker` → `validateEnforcement()` | 0009 |
| Revalidation after a network-path change, and each recovery retry | `EnforcementVerifying` inside the daemon | 0006 |

## The controlled test domain

A project-owned Cloudflare Worker with per-hostname custom domains. Issue #15's
testing decisions require a project-controlled zone: "localhost and public
Websites cannot determine pass or fail."

| Hostname | Role |
|---|---|
| `blocktest.redspring.dev` | apex of the test tree |
| `old.blocktest.redspring.dev` | **the probed name** — lent to the provider, expected to be dropped |
| `new.blocktest.redspring.dev` | **the control** — never lent, expected to answer |
| `deep.old.blocktest.redspring.dev` | nested under the probed name; belongs to the fuller matrix in issues #10–#13 |

All four answer HTTP 200 over HTTPS with the body `ok <hostname>`. Deployment
config lives in `Infra/blocktest/`; redeploy with `npx wrangler deploy` from
that directory.

**Why two siblings rather than a domain plus some third-party control.** Both
names are the same origin on the same shared Cloudflare anycast addresses. That
makes the hostname the *only* variable between the two connections: if the
control answers and the probed name does not, the difference cannot be the
network, the route, the origin, or the certificate — it is the filter
attributing a flow to a name and dropping it.

**The addresses are not Retreat's.** They are anycast addresses shared with
unrelated properties — precisely the shared-infrastructure ambiguity
`EvidenceBoundedPolicy` is written for. No assertion anywhere treats them as
unique to the test domain: every check here is name-based, and the response body
names the host that answered.

**Connection coalescing.** HTTP/2 lets a client reuse one connection for two
names when a single certificate covers both — which would mean the second probe
never becomes a new flow and the filter never gets to judge it. Two things
prevent it. Cloudflare mints a dedicated certificate per custom domain, and
neither covers the other name (`old.`'s SANs are `redspring.dev`,
`old.blocktest.redspring.dev`, `*.old.blocktest.redspring.dev`). And
`URLSessionDiagnosticProber` uses a fresh ephemeral `URLSession` per probe and
invalidates it, so there is no pool to reuse. If the zone is ever reissued under
one certificate, the second mitigation is what still holds.

## The check

1. **Pre-flight, offline.** Read the filter configuration. Not approved →
   `extensionNotApproved`. Not armed → `filterNotArmed`. Neither answer needs
   the network, which matters for ADR 0017 and means the user gets a cause they
   can act on rather than a mysterious connection failure.
2. **Lend the ephemeral entry.** `FilterArmingCoordinator` — the only writer of
   the enforcement directive — publishes a directive carrying a
   `ValidationProbe` for the probed name *alongside* the Commitment's Scope. If
   the write fails, the check reports `inconclusive` and stops: probing a
   hostname the provider was never told about proves nothing.
3. **Two connections**, probed name first, then the control, each through the
   ordinary network stack.
4. **Withdraw the entry**, on every path out.
5. **Verdict:**

| probed | control | verdict |
|---|---|---|
| did not complete | answered | **passed** |
| did not complete | did not complete | `networkUnavailable` |
| did not complete | answered by something else | `inconclusive` |
| answered | anything | `connectionNotDropped` |
| answered by something else | anything | `inconclusive` |

"Answered by something else" is a 200 whose body is not `ok <hostname>` — a
captive portal or interception proxy. Without that check, a portal answering 200
for everything would read as a healthy network and turn an intercepted probe
into a pass.

## The ephemeral entry is not a Scope

A **Scope** is the set of Websites a Commitment makes unavailable: resolved at
activation, inspectable in the UI, additive-only. A diagnostic hostname is none
of those. So `ValidationProbe` is a separate field on the enforcement directive
that:

- never joins `Scope.domains` and never appears in `DaemonStatus`;
- never mints a Scope generation;
- carries its own `expiresAt` (≤ 20 seconds), which the provider honours without
  being told — so a daemon killed mid-check cannot leave a domain blocked;
- is carried forward by a mid-check strengthening rather than erased by it, and
  removed by exactly one withdrawal.

## Refusing activation

`EnforcementReadinessReport.activationRefusal(asOf:)` is the rule, and both ends
read it: the daemon refuses `activate` over XPC, and the activation flow refuses
before it will show a confirmable preview. A verdict is current for 120 seconds
— the same window ticket 0009's flow re-checks on, so the daemon can never
refuse a confirm the user was shown as permitted.

A *failed* verdict is reported as the failure even once it has aged out;
replacing a named cause with "your check is old" would swap a real explanation
for a procedural one.

Readiness is deliberately **not durable**. A restarted daemon has validated
nothing and refuses activation until it runs the check again.

## What losing the diagnostic service can and cannot do

ADR 0017: it may change what Retreat *says*, never what it *enforces*. A failing
check produces `unverified`, which ADR 0018's machine turns into Degraded — a
state that keeps enforcing and keeps retrying until the End Time. The validator
holds nothing that could shorten a Commitment, shrink a Scope, disarm a filter,
or stop publishing a directive; strengthening and extension are not gated on it
at all.

## What automated tests cover, and what they cannot

`swift test` covers the verdict table, every typed result, the network-down
vs. filter-working distinction, the lending and withdrawal of the entry, its
expiry, the activation gate, and the response-identity rule — all against an
injected connection layer. **CI never reaches `blocktest.redspring.dev`**, and
nothing in the suite requires it.

What no test process can establish: that a `NEFilterNewFlowVerdict.drop()`
actually prevents a `URLSession` request from completing. That needs a signed,
human-approved system extension. Below is the checklist for it.

## Manual verification

**Blocked on the signed build** (issue #21): the system extension has never been
activated on any machine, so `filterPathReadiness()` reports not approved and
every run returns `extensionNotApproved`. That is the honest answer, and it is
what the check is *supposed* to say in that state. Run the rest once the signed
build exists; record the transcript on issue #23.

Prerequisites: steps 1–4 of the manual verification in
`docs/enforcement/network-extension.md` (signed build, approved extension,
loaded daemon).

1. **Unapproved extension is named.** Before approving the extension, run
   `./Scripts/dev-daemon.sh validate`. Expect `extensionNotApproved` and exit
   code 2. Confirm with `nettop`/`tcpdump` that **no** connection to
   `blocktest.redspring.dev` was attempted — the pre-flight must be offline.
2. **Disarmed filter is named.** Approve the extension, leave the filter
   disarmed (no Commitment, no Retreat UI running). Run `validate`. Expect
   `filterNotArmed`, exit code 2, and again no network traffic.
3. **The check passes with the filter armed.** Start a Commitment over any
   Website, so the filter arms. Run `validate`. Expect `"validation": "passed"`
   and exit code 0.
4. **The entry never persists.** Immediately after step 3, inspect
   `/Library/Application Support/Retreat/enforcement-directive.json`. It must
   contain the Commitment's Scope and **no** `validation` field. Then confirm
   `curl -v https://old.blocktest.redspring.dev/` succeeds again — the entry is
   gone, not merely unlisted.
5. **The entry expires on its own.** With a Commitment active, run `validate`
   and `kill -9` the daemon inside the window. Confirm the directive on disk
   still names the entry, and that `curl https://old.blocktest.redspring.dev/`
   succeeds once 20 seconds have passed — the provider stopped honouring it with
   no daemon to tell it to.
6. **The check fails with the filter disarmed.** Let the Commitment expire (or
   use a short one), quit Retreat so the filter disarms, and run `validate`.
   Expect `filterNotArmed`.
7. **Network down is not a pass.** With the filter armed, disable networking
   entirely and run `validate`. Expect `networkUnavailable`, **not** `passed`.
   This is the single most important line in the checklist: it is the failure
   mode that would let Retreat claim proof from an unplugged cable.
8. **A working filter is distinguished from a dead network.** With the filter
   armed and the network up, confirm `curl https://new.blocktest.redspring.dev/`
   succeeds while the check reports `passed`.
9. **The Commitment is untouched throughout.** After every run above, confirm
   `./Scripts/dev-daemon.sh status` reports the same Scope, the same generation,
   and remaining duration that only decreased by elapsed time.
10. **Degraded, not weakened.** With a Commitment active, block
    `blocktest.redspring.dev` at the router and force a network-path change (turn
    a VPN on). Confirm the Commitment goes Degraded with reason `pathUnverified`,
    that its Scope is still enforced (`curl` to a scoped Website still fails),
    and that exactly one notification-worthy transition was emitted.
11. **No history.** Confirm neither `/Library/Application Support/Retreat/` nor
    `log show --predicate 'process == "RetreatDaemon"'` records which hostnames
    were probed, when, or how often, beyond the current verdict (ADR 0011).

## Seams left for later tickets

- **Onboarding's test step (0012)** renders running / success / failure and the
  retry. This ticket provides the verdict and the request; no onboarding UI
  exists yet.
- **`extensionIsApproved` is inferred** from macOS holding a filter
  configuration that names Retreat's provider — a root daemon has no approval
  API. Conservative in the right direction (a missing configuration reports not
  approved), but replacing the inference belongs with issue #21's signed-build
  work and issue #9's health state machine.
- **The daemon does not validate at start-up.** ADR 0014 ties validation to
  Retreat being opened, and how the daemon learns a presentation process is
  running is ticket 0014's decision. Until then the check runs when a surface
  asks for it and when ADR 0018's revalidation fires.
- **Mapping onto ADR 0018's three reasons** collapses five validation failures
  into `failedOpen` and `pathUnverified`. Widening the reason vocabulary is a
  decision **issue #9** owns.
- **The fuller matrix** — CNAMEs, multiple addresses, IPv6, HTTP/3, DoH/DoT,
  ECH, varied TTLs, `deep.old.` and sibling behaviour under a narrow Scope —
  belongs to the physical-Mac proofs in issues #10–#13.
