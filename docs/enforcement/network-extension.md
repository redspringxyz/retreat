# The RetreatFilter content-filter system extension

Ticket 0005 (issue #21). Everything here is the part of the enforcement
mechanism that a machine cannot check: Apple entitlements, provisioning, and
the steps a human has to take at System Settings.

The provisional composition — a firewall-grade socket-flow content filter in a
global Network Extension system extension, backed by the root launch daemon —
remains subject to issue #1's architecture acceptance program. Building it does
not accept it.

## Components

| Component | Bundle identifier | Role |
|---|---|---|
| `Retreat.app` | `com.redspring.Retreat` | Requests activation of the extension. Holds no Commitment authority. |
| `com.redspring.Retreat.filter.systemextension` | `com.redspring.Retreat.filter` | `NEFilterDataProvider`. Classifies flows, drops the ones it can positively attribute to the Scope. |
| `RetreatDaemon` | `com.redspring.Retreat.daemon` | Publishes the Scope and arms/disarms the filter configuration. |

The extension is embedded at `Retreat.app/Contents/Library/SystemExtensions/`.
Its bundle and executable are named by its bundle identifier rather than by the
`RetreatFilter` target, because `sysextd` refuses an extension whose identifier
and service path disagree — see the naming note in
[docs/distribution.md](../distribution.md) (issue #69).

## Entitlements and provisioning

| Target | Entitlement | Why |
|---|---|---|
| `Retreat` | `com.apple.developer.system-extension.install` | `OSSystemExtensionRequest` activation. |
| `RetreatFilter` | `com.apple.developer.networking.networkextension` = `content-filter-provider` | Run as a content-filter provider. |
| `RetreatDaemon` | `com.apple.developer.networking.networkextension` = `content-filter-provider` | Configure `NEFilterManager` (ADR 0014 arming). |

Files live in `Retreat/Entitlements/`.

**Apple-account assets — done.** No Apple approval is required for
`content-filter-provider`: the request-form process applies only to
special-approval APIs like `NEHotspotHelper`, and content filters have been
generally available for Developer ID distribution since macOS 10.15 (confirmed
by DTS in [forum thread 737894](https://developer.apple.com/forums/thread/737894)).
The Network Extension capability is enabled on the App IDs for
`com.redspring.Retreat` and `com.redspring.Retreat.filter`, and two Developer
ID provisioning profiles exist. They live in `Signing/*.provisionprofile`
(gitignored — re-download from the developer portal on a fresh machine).

Two signing facts for whoever builds the distributable (tickets 0012/0016):

- A Developer ID-signed build must use the **`-systemextension`-suffixed**
  entitlement value — `content-filter-provider-systemextension` — in place of
  the plain value in `Retreat/Entitlements/`, which is for development and App
  Store signing. With Xcode 26 or earlier the Organizer's Direct Distribution
  flow cannot export a Network Extension app; archive, then swap profiles and
  suffixed entitlements in and re-sign inside-out (see the thread above).
- `RetreatDaemon` is a bare executable, and only bundles can embed a
  provisioning profile, so under Developer ID it is signed **without** the
  restricted entitlement (issue #73): signing it with the entitlement produced a
  daemon AMFI kills at exec, observed 2026-07-26 on macOS 15.7. Whether
  `NEFilterManager` configuration from a root daemon needs the entitlement at
  all is the half still open.

**What is still missing to activate on a real Mac:**

1. ~~`ENABLE_APP_SANDBOX = NO` on the app target.~~ **Decided by ticket 0016**:
   the app target is not sandboxed, because a sandboxed app can neither install
   a system extension nor register a launch daemon. See `docs/distribution.md`
   § "The app sandbox is off".
2. ~~A signed build.~~ **Scripted by ticket 0016**: `Scripts/release.sh`
   archives, embeds the profiles, applies the suffixed entitlements from
   `Retreat/Entitlements/DeveloperID/`, re-signs inside-out, notarizes and
   staples. It has not been *run* — it needs the certificate and the profiles,
   and its checklist is in `docs/distribution.md`.
3. ~~The project-controlled test domain.~~ **Done** — `blocktest.retreat.computer`
   with `old.`, `new.` and `deep.old.` subdomains, all answering
   `ok <hostname>` over HTTPS. See `docs/enforcement/validation.md`.

Half of the daemon's restricted-entitlement question is answered — signing with
it is fatal, so the release signs without it — and half is open: whether the
unentitled daemon can arm the filter. `docs/distribution.md` § "The daemon's
restricted entitlement" (issue #73).

CI never signs (`CODE_SIGNING_ALLOWED=NO`), so none of this affects the build.

## Manual verification

Needs a physical Mac with SIP at its standard setting, the assets above, and a
human. Record transcripts on issue #21.

1. **Install.** Build the Release configuration signed with Developer ID, copy
   `Retreat.app` to `/Applications`, and launch it. macOS shows the system
   extension approval prompt.
2. **Approve.** System Settings ▸ General ▸ Login Items & Extensions ▸ Network
   Extensions (press the ⓘ). Confirm `systemextensionsctl list` shows the
   extension as `[activated enabled]`.
3. **Re-verify the deep-link identifiers.** With Retreat closed, open a pane
   Retreat does *not* link to, then run each identifier below and record where
   System Settings actually lands. An identifier macOS no longer recognises
   opens the app at whatever pane it was last on rather than failing, which is
   why the previous pane must be somewhere else — and why no automated test can
   do this.

   | Identifier | Expected pane |
   |---|---|
   | `x-apple.systempreferences:com.apple.LoginItems-Settings.extension` | General ▸ Login Items & Extensions |

   **Observed 2026-07-26 (macOS 15.x, from the screen recording on issue #55):**
   `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension`
   opens Privacy & Security, and that pane carries **no system-extension Allow
   UI at all** — the user scrolled the whole pane looking for something to allow
   and found nothing about Retreat. On macOS 15 system-extension approval moved
   to General ▸ Login Items & Extensions ([Apple,
   HT120363](https://support.apple.com/en-us/120363)), so that identifier is
   gone from the app and this table has one row. If a later macOS moves it
   again, this is the step that catches it.

   There is deliberately no identifier for the Network Extensions sheet itself:
   Apple documents none (DTS, [developer forums thread
   764604](https://developer.apple.com/forums/thread/764604)), so Retreat names
   the sheet in its numbered steps instead of pretending to open it.
4. **Load the daemon.** `Scripts/dev-daemon.sh load` (needs `sudo`).
5. **Arm.** Activate a Commitment whose Scope contains a **project-controlled
   test domain**. Confirm the filter configuration is enabled (System Settings
   shows Retreat under Network Extensions as on).
6. **Blocked domain fails at connection level.** `curl -v https://<scoped test
   domain>/` must fail at connect, not with an HTTP error page (ADR 0002). Try
   the apex, a nested subdomain, IPv4 and IPv6.
7. **Unrelated domain succeeds.** `curl -v https://<unscoped control domain>/`
   must succeed unchanged (story 51).
8. **Sibling of a narrow subdomain.** With only `old.<test domain>` in Scope,
   `curl` to `new.<test domain>` must succeed and `curl` to
   `deep.old.<test domain>` must fail (ADR 0002, story 4).
9. **Strengthening takes effect without collateral.** Strengthen the Commitment
   to add a second domain; new connections to it must fail while an in-progress
   download from an unrelated domain continues uninterrupted.
10. **Disarmed means zero callbacks.** With no Commitment and no Retreat user
    interface running, confirm the filter configuration is disabled and that
    `log stream --predicate 'subsystem == "com.redspring.Retreat.filter"'`
    reports nothing while browsing.
11. **No history.** Confirm `/Library/Application Support/Retreat/` contains
    only `commitment-checkpoint.json`,
    `commitment-checkpoint.last-known-good.json` and
    `enforcement-directive.json`, and that neither the directive nor either
    record holds anything beyond the Scope's domains and the Commitment's own
    metadata (ADR 0011, stories 81 and 84).
12. **Recovery from a damaged record.** With a Commitment active, corrupt
    `commitment-checkpoint.json` (flip a byte) and restart the daemon. It must
    come back enforcing the last-known-good Scope, report Degraded with reason
    `recoveringFromCorruption`, and rewrite the current record. Then corrupt
    both records and restart: it must fail open, report Degraded with reason
    `failedOpen`, and say so exactly once (ADR 0018, stories 67–71).

Ticket 0007's end-to-end validation has its own checklist in
`docs/enforcement/validation.md`; run it after step 5 here.

The full enforcement matrix — Safari, Chrome, Firefox, curl, Network.framework
and a BSD-socket harness against a controlled DNS zone with CNAMEs, shared
addresses, DoH/DoT, QUIC and ECH — belongs to the physical-Mac proofs in issues
#10–#13, not here.

## Known gap: story 52

An active Commitment is supposed to terminate existing connections that Retreat
can positively attribute to its Scope before activation is acknowledged.

What is implemented:

- The daemon writes the new Scope **before** `activate` returns, because
  `CommitmentAuthority` announces state changes synchronously inside the call
  that made them. Every flow opened from that instant on is judged against it.
- A flow still under the provider's bounded peek window is re-judged against
  the current Scope generation and the associations learned since, and denied
  on the next read or write.

What is not, stated plainly:

- **The re-judge path does not reach connections that predate the Commitment.**
  While nothing is in Scope every flow is released from inspection
  immediately — that is the performance budget working as intended — so at the
  moment a Scope arrives there is nothing still under inspection for it to
  catch. What the re-judge path actually buys is a flow opened *during* a
  Commitment that carried no name evidence at first and became attributable a
  moment later, plus flows caught by a mid-Commitment strengthening.
- **A released flow cannot be reclaimed.** macOS gives a socket-flow content
  filter no API to terminate or re-inspect one, so an established connection to
  a Website in Scope at activation survives until it is next re-established.

This is a real gap against story 52 and the testing decision that "a Commitment
is not considered active until existing positively attributed scoped flows are
terminated". It is flagged for issues #10–#13 rather than narrowed away. If the
proofs reject it, the fallback worth investigating is whether the daemon —
which is root — can close the offending sockets directly, rather than trying to
make the provider do something it has no API for.

## Deliberate deviations from ticket 0005's wording

Two, both argued at the point in the code where they take effect:

1. **Nameless flows are held for a bounded outbound peek** rather than released
   at once (`FlowDisposition.allowUnderInspection`). The ticket says allowed
   flows get `.allow()` verdicts that release them. Named flows — nearly all
   real traffic — and every flow when nothing is in Scope do exactly that, so
   the budget's actual requirement is met. The exception exists because a client
   that resolved a name itself and connected to a bare address is precisely the
   case the ticket's own "deny on next read/write" item needs something to act
   on. Reverting is one line in `EvidenceBoundedPolicy.disposition`.
2. **Associations come only from `NEFilterFlow` metadata, not DNS answers.** A
   `NEFilterDataProvider` is not on the resolver path. Seeing answers would need
   a second `NEDNSProxyProvider` — another human approval, and a component that
   would observe every name this Mac looks up whether or not it is in Scope,
   which is a poor trade against ADR 0011.
