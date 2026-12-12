# End-to-end enforcement validation

Retreat checks that a fresh connection to a controlled hostname fails during a
short challenge and succeeds before and after it. A successful challenge is
evidence about those requests. It cannot identify a running provider instance,
prove adoption of an exact revision, or guarantee coverage of other hosts,
browsers, cached pages or connections that were already open.

## What runs

Onboarding, Review, active Scope changes, restoration and recovery use the
same daemon validator. Simultaneous callers share one task. A later environment
waits for the previous owner to withdraw its probe. The authority rejects a
result if the Scope, configuration or network path changed during the check.

The [diagnostic Worker](../../Infra/blocktest/worker.js) returns HTTP 200 and
`ok <hostname>` over HTTPS. The test uses `old.blocktest.retreat.computer` as
its challenge and `new.blocktest.retreat.computer` as the control. The apex
and `deep.old.blocktest.retreat.computer` are available for manual coverage
checks. The names can share addresses with unrelated sites. No address is
assumed to belong exclusively to Retreat.

1. Inspect macOS preferences and confirm the expected socket filter is enabled.
   Initial consent waits for the app's explicit arming request after extension
   approval. The daemon can inspect which provider is named in preferences.
   The app separately checks system extension properties.
2. If either diagnostic name falls within the active Scope, return
   `inconclusive`. Never exempt a selected Website or send the person's list
   over the network.
3. Establish reachability and verify response identities for both names in
   parallel. Each request uses a fresh ephemeral session, rejects redirects,
   ignores cookies and caches, and reads at most 512 bytes of response body.
4. Publish a new revision containing the unchanged Scope and a short-lived
   `ValidationProbe`. Read it back and confirm configuration again. The probe
   expires after at most 20 seconds independently of normal withdrawal.
5. Require a connection rejection for the challenge host, the expected response
   from the control, and a second rejection for the challenge. Recheck the
   directive while the probe is still live.
6. Withdraw the probe on every exit after lending. A pass also requires the
   expected response from the challenge host after withdrawal, another
   preference check and the current publication without the probe.
7. Record the verdict only if the environment is still current. Return to the
   ordinary arming policy. A disarmed idle Mac cannot use a previous pass to
   start a Commitment.

A request has a three-second timeout. After a publication, a result consistent
with the previous state permits one repeat after 300 ms. At most seven
sequential request rounds and two waits consume 21.6 seconds of the 30-second
XPC deadline. A slow preference operation can still outlive the caller's
deadline. A timeout supplies no evidence of enforcement.

## Interpreting failures

| Observation | Result |
|---|---|
| Missing provider configuration | `extensionNotApproved` (an inference from preferences) |
| Filter disabled after arming | `filterNotArmed` |
| Both test hosts unreachable | `networkUnavailable` |
| Challenge host still answers during the probe | `connectionNotDropped` |
| Collision with Scope, one unreachable host, unexpected response, cancellation, stale publication or other uncertainty | `inconclusive` or discarded as obsolete |

A candidate rejection means Foundation's
[`cannotConnectToHost`](https://developer.apple.com/documentation/foundation/urlerror/code/cannotconnecttohost)
or [`networkConnectionLost`](https://developer.apple.com/library/archive/qa/qa1941/_index.html)
before the HTTP response. A signed test on macOS 15.7.7 showed the network
filter terminating the connection before TLS and URLSession reporting -1005.
An interrupted response body never counts. An unavailable server can produce
the same errors, so a single rejection never
passes the check. DNS failures, TLS errors, cancellations, timeouts and other
errors cannot count as rejections. Other software could mimic the observed
sequence and an OS version could expose a real drop differently. Verify the
signed build on each supported OS before relying on this mapping.

A new Commitment requires an enabled configuration and a passing result no
older than 120 seconds at the authority. Readiness does not survive restart.
During a Commitment, losing the diagnostic service changes health to Degraded
and starts retrying with backoff. The provider continues matching the saved
Scope locally until expiry. Material path changes invalidate evidence. On
reconnection an idle Mac with an enabled filter can retry a needed check.

## Signed acceptance checks

Use a disposable test Mac or clean VM snapshot with the distribution build,
then repeat sleep and network changes on hardware. Keep logs limited to
versions, revisions, aggregate counts, timing and synthetic outcomes.

- Deny extension and filter consent separately. Confirm there is no unsolicited
  repeat prompt. Grant each permission and retry without relaunching. Revoke
  the configuration during Review and confirm activation is refused.
- Run setup and Review concurrently. Confirm one challenge and one withdrawal.
  Check the provider's local adoption logs against the directive revisions.
  Confirm the actual Foundation outcome on a new flow when the provider
  returns a drop. Check successful baseline and release, and an allowed sibling.
- With a working control, inject a DNS failure, TLS failure, timeout and
  persistent connection refusal for the challenge host. None should pass.
  Repeat offline and reconnect with the app open. Check that recovery runs.
- Start with an unrelated test site, then strengthen during a challenge.
  Confirm the old result cannot mark the new Scope healthy. With the test
  apex selected, expect an inconclusive check and both names still blocked.
- Restart the daemon and provider independently. Interrupt a publication and
  replace the delivery directory. Confirm convergence to the latest Scope.
  A saved active Commitment must remain unverified until checked again.
- Stop the daemon during a probe in an isolated fixture, suppressing restart
  only in the fixture. Verify independent probe expiry, then Scope expiry
  across sleep on the same boot. Verify restoration separately after reboot.
- Compare cold and reused connections across browsers and native clients,
  IPv4 and IPv6, VPNs, encrypted DNS, shared addresses and HTTP/3. Record
  missed and unrelated drops separately. Confirm that diagnostics contain
  no real domains, flow addresses or browsing history.

Swift package tests use injected clocks, local temporary files and synthetic
network outcomes. They do not install an extension or exercise real drops.

## Recording fresh connections

Run `bash Scripts/check-filter.sh baseline` in an isolated signed test session
to collect a CSV sample from the four fixed diagnostic hosts. Use `narrow`
after selecting the old subdomain, `apex` after adding its parent and
`released` after expiry. These arguments only label expected outcomes.
The script makes four HTTPS requests and never changes a Commitment.
Selecting the challenge host intentionally makes the app's own check
inconclusive. Record that collision as a separate case.

A curl connection failure can have other causes. Compare against baseline,
the allowed sibling, provider observations and the post-expiry sample. Keep
browser-specific trials separate. Include the OS build, Retreat build and
selected provider build alongside each sample.
