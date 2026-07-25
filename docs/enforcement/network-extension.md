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
| `RetreatFilter.systemextension` | `com.redspring.Retreat.filter` | `NEFilterDataProvider`. Classifies flows, drops the ones it can positively attribute to the Scope. |
| `RetreatDaemon` | `com.redspring.Retreat.daemon` | Publishes the Scope and arms/disarms the filter configuration. |

The extension is embedded at `Retreat.app/Contents/Library/SystemExtensions/`.

## Entitlements and provisioning

| Target | Entitlement | Why |
|---|---|---|
| `Retreat` | `com.apple.developer.system-extension.install` | `OSSystemExtensionRequest` activation. |
| `RetreatFilter` | `com.apple.developer.networking.networkextension` = `content-filter-provider` | Run as a content-filter provider. |
| `RetreatDaemon` | `com.apple.developer.networking.networkextension` = `content-filter-provider` | Configure `NEFilterManager` (ADR 0014 arming). |

Files live in `Retreat/Entitlements/`.

**What is still missing to activate on a real Mac.** These are Apple-account
assets, not code, and none of them can be produced from this repository:

1. **The Network Extension capability** on the team's Apple Developer account.
   `content-filter-provider` for a directly distributed (non-App Store) app
   needs Apple's approval of a Network Extension entitlement request. Until it
   is granted, no provisioning profile can carry the entitlement and the
   extension cannot be signed.
2. **Developer ID provisioning profiles** for `com.redspring.Retreat` and
   `com.redspring.Retreat.filter` carrying the entitlements above. Automatic
   signing cannot mint these for entitlements the account does not hold.
3. **`ENABLE_APP_SANDBOX = NO` on the app target.** A sandboxed app cannot
   install a system extension, and cannot register a launch daemon with
   `SMAppService` either — the same blocker ticket 0003 recorded on issue #19.
   Flipping it is a distribution decision owned by tickets 0012 and 0016, so
   this ticket left the shared build settings alone rather than deciding it
   silently.

CI never signs (`CODE_SIGNING_ALLOWED=NO`), so none of this affects the build.

## Manual verification

Needs a physical Mac with SIP at its standard setting, the assets above, and a
human. Record transcripts on issue #21.

1. **Install.** Build the Release configuration signed with Developer ID, copy
   `Retreat.app` to `/Applications`, and launch it. macOS shows the system
   extension approval prompt.
2. **Approve.** System Settings ▸ General ▸ Login Items & Extensions ▸ Network
   Extensions. Confirm `systemextensionsctl list` shows the extension as
   `[activated enabled]`.
3. **Load the daemon.** `Scripts/dev-daemon.sh load` (needs `sudo`).
4. **Arm.** Activate a Commitment whose Scope contains a **project-controlled
   test domain**. Confirm the filter configuration is enabled (System Settings
   shows Retreat under Network Extensions as on).
5. **Blocked domain fails at connection level.** `curl -v https://<scoped test
   domain>/` must fail at connect, not with an HTTP error page (ADR 0002). Try
   the apex, a nested subdomain, IPv4 and IPv6.
6. **Unrelated domain succeeds.** `curl -v https://<unscoped control domain>/`
   must succeed unchanged (story 51).
7. **Sibling of a narrow subdomain.** With only `old.<test domain>` in Scope,
   `curl` to `new.<test domain>` must succeed and `curl` to
   `deep.old.<test domain>` must fail (ADR 0002, story 4).
8. **Strengthening takes effect without collateral.** Strengthen the Commitment
   to add a second domain; new connections to it must fail while an in-progress
   download from an unrelated domain continues uninterrupted.
9. **Disarmed means zero callbacks.** With no Commitment and no Retreat user
   interface running, confirm the filter configuration is disabled and that
   `log stream --predicate 'subsystem == "com.redspring.Retreat.filter"'`
   reports nothing while browsing.
10. **No history.** Confirm `/Library/Application Support/Retreat/` contains
    only `commitment-checkpoint.json` and `enforcement-directive.json`, and that
    the directive holds only the Scope's domains (ADR 0011, stories 81 and 84).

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
