# Retreat reliability and macOS compatibility review

Reviewed 12 December 2026 at `29c50d6` · Retreat 1.3 (4) · Baseline findings before the implementation in this branch

## Implementation status

The working tree implements the native socket-filter approach. The findings
below refer to the original commit. The characterization probes reproduce
that commit's defects and run separately from the corrected regression suites.

| Area | Changes in the working tree | Evidence still needed |
| --- | --- | --- |
| Setup and recovery | Inspect installed builds, announce the UI before consent, distinguish denial from transport errors, share checks, preserve setup completion separately and offer retry with local diagnostics | Fresh signed installs, grant and revoke, multiple installed builds, restart-required replacement and network recovery on each supported OS |
| Commitment | Save candidates before success, mirror the latest state, order status replies, reconcile lost commands, recover continuous time and cap extensions by elapsed duration | Real sleep, power loss, storage pressure and daemon crash |
| Filtering | Revisioned on-disk publication, directory recovery, independent expiry, reloaded preferences and a fresh baseline, challenge, control and withdrawal check | Signed provider adoption, actual rejection error and browser coverage. See [validation](../enforcement/validation.md) |
| Maintenance | Disable silent downloads, check compiled Sparkle callbacks, persist an exclusive idle lease, stop uninstall after a failed prerequisite and protect feed history | Previous build to signed candidate, including an already staged update. See [updates](../design/updates.md) |
| App and builds | Batched background saves with atomic replacement, opt-in website icons, isolated UI fixtures and two CI lanes | Windowed UI tests, CI on both hosts, signed Intel and Apple silicon runs |

The local implementation checks passed on macOS 15.7.7 with Xcode 26.3.
SwiftPM reported 457 passing tests and the Xcode hosted result reported 571.
The unsigned optimized app, daemon and extension were built for arm64 and
x86_64. The website build and local distribution fixtures passed.

### Signed reinstall on Apple silicon, macOS 15.7.7

The app, user collection and daemon records were removed before setup.
macOS retained inactive extension records until reboot. This exercised a
reinstall on a previously configured Mac. A first install on a pristine Mac
still needs testing.

- The local signing dry run launched and registered its daemon, then macOS
  refused the extension with code 8. Gatekeeper reported an unnotarized
  Developer ID. After Apple accepted the same image, retry reached approval.
- The notarized 4.1 test build reached network consent but repeatedly reported
  an inconclusive check. Network logs showed the filter closing the test
  connection before TLS. URLSession reported -1005. The revised
  [validator](../enforcement/validation.md) considers this a candidate drop
  only before a response arrives.
- After removal of 4.1, the notarized 4.2 test build passed the first setup
  check about two seconds after consent. The collection window opened empty.
  After restoration, the app reopened directly to the collection and passed
  an idle check. Both collection files matched the backup byte for byte.

No Commitment was started. The diagnostic covers its own test connections.
Browser traffic, reboot, Intel execution and other OS versions remain untested.

## Baseline review

**Keep the SwiftUI app, daemon and Network Extension. Change how they establish that a Commitment is working.** The most important failure is a confident answer based on incomplete evidence. A successful save to Network Extension preferences, a failed HTTPS request, a recoverable checkpoint and a filter using the latest Scope are four different facts. The current app can show success with only some of them.

I would keep the single active Commitment, additive changes, local Website collection, finite duration and ability to quit the UI. I treated the existing design decisions as historical context. The proposals below assume reliable everyday self-commitment matters more than resisting an administrator who deliberately removes software. A stronger requirement changes the distribution strategy, discussed below.

## How to prioritize the work

| Order | Change | What a user should be able to rely on |
| --- | --- | --- |
| 1 | Fix update deferral and stop automatic daemon removal during connection repair | Quitting, updating or retrying setup will not quietly interrupt a Commitment. |
| 2 | Make activation durable and track the exact Scope the provider is using | A confirmed change survives a crash. If delivery is uncertain, the app explains what it saved and what it is still checking. |
| 3 | Serialize checks, reconcile macOS state and add a recovery action | Two windows get the same answer. A transient network outage never requires relaunching Retreat. |
| 4 | Fix elapsed time and supervise expiry independently of the UI | A closed laptop, daemon failure or missed file event cannot leave the Website blocked indefinitely. |
| 5 | Measure browser coverage on signed builds, then choose additional coverage | Users know what happens to a new request, an existing tab and an unrelated site on the same network. |

Start the signed test matrix alongside step 1. It determines which proposed provider changes are practical. I would hold a release that promises uninterrupted blocking until steps 1–4 pass the relevant lifecycle tests.

## What I verified

- **Local build** on Apple silicon, macOS 15.7.7, Xcode 26.3, Swift 6.2.4, macOS 26.2 SDK. All 420 Swift package tests passed. Xcode reported 562 app tests passed, 569 executions including parameterized cases. The unsigned Release build produced an arm64 and x86_64 app. There were ten distinct Swift warning locations in Release, including the Sparkle mismatch below.
- **Installed copy, read only.** The running app and enabled filter were build 4. The daemon answered over XPC with idle state, enabled configuration and a previous passing check. macOS also listed two old build 1 extensions awaiting removal on reboot. A check for any matching identifier could pick the wrong copy. Both public diagnostic hosts returned their expected distinct bodies. The live appcast included build 4. These observations establish a working connection to the daemon and reachable services on this Mac.
- **Controlled simulations.** All 11 [characterization probes](ReviewTests.swift) reproduced the behaviors discussed below in a temporary package copy. A pass in this suite means the current behavior occurred, including defects. The experiments use fake clocks, explicit failure injection, temporary files and in-memory collaborators. Direct authority tests isolate the component beneath the XPC gate.
- **Limits.** I left the running installation alone. No new Commitment, filter reconfiguration, signed update, reboot, live browser blocking test or UI automation. The unit-test app uses `TestHostApp` in `Retreat/Retreat/main.swift`. Intel execution and macOS 26/27 remain unverified. A universal build establishes compilation only.

## Release blockers and failure modes

### 1. Sparkle can skip Retreat's update decision

**Confirmed in the compiled adapter.** In [SparkleUpdater.swift](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/Retreat/Retreat/Updates/SparkleUpdater.swift#L148), the last argument is `untilInvoking:`. The resolved Sparkle 2.9.4 protocol requires `untilInvokingBlock:`. Xcode warns about a near match. The arm64 Release method table and demangled symbols show Objective-C methods for the feed and install-on-quit callbacks, with no implementation of the postponement callback. The tests exercise the decision model and configuration, so they pass.

There is a second, independent issue. [UpdaterConfiguration.swift](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/Retreat/Retreat/Updates/UpdaterConfiguration.swift#L42) sets `automaticallyInstallsUpdates` to false, but the adapter never reads it. It enables automatic downloads. Sparkle documents that taking over the on-quit handler still allows an installation attempt on termination, and the relaunch callback can be skipped. See [SPUUpdaterDelegate](https://sparkle-project.org/documentation/api-reference/Protocols/SPUUpdaterDelegate.html) and [Sparkle settings](https://sparkle-project.org/documentation/customization/).

**Change now.** Match the exact selector and test the production delegate with `responds(to:)`. Disable automatic installation with `SUAllowsAutomaticUpdates = NO`, remove the automatic-download override and keep update discovery separate. Until a full install flow is verified, defer interactive update offers while active or unknown. In the longer term, coordinate the install with the daemon. Acquire a bounded, exclusive maintenance reservation while positively idle, reject new activations during replacement, then release it on verified reconnect, cancellation or timeout. Test an already staged update, a manual update, quitting, and starting a Commitment while an update prompt is open. A selector fix alone cannot cover all four.

### 2. Activation can succeed without a durable Commitment

**Reproduced.** [CommitmentAuthority.commit](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatAuthority/CommitmentAuthority.swift#L367) mutates the machine before saving. On failure it schedules a fault and returns the existing success status. With a throwing checkpoint store, the activation returned healthy and active. A fresh authority over the same store was idle. In production the asynchronous reporter can mark the current process Degraded later. It cannot make the original acknowledgement durable.

[DurableCommitmentStore.record](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatAuthority/CommitmentCheckpointStore.swift#L317) saves the *previous* record as fallback. In a second probe, corrupting the current file immediately after adding a Website recovered generation 1 instead of 2, losing the addition. The reverse can replay an active record after expiry. The sequence field alone cannot reconstruct a lost change.

**Change.** Compute a candidate from a copy of the machine. Check readiness and validate the command in the same actor turn. Persist the decision before promoting it and publishing status. Refuse a new Commitment on a definite pre-commit write failure. Preserve the previous active state on a failed strengthening. If persistence succeeds and provider delivery fails, retain the new Commitment, report it as active and Degraded, and retry delivery. Never send the person back to Begin after a durable success.

For a small local store, a versioned journal of accepted changes plus snapshots is enough. Alternatively use a SQLite transaction for current state, command ID and pending publication. Keep a validated redundant record of the latest accepted changes, including expiry, and test recovery at each write boundary. Define what happens when every copy is unreadable. Bound retention to the current Commitment and the recovery data needed for it. A permanent history is unnecessary.

### 3. A healthy daemon can be ahead of its provider

**Reproduced at the component boundary.** [restoreEnforcement](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatAuthority/EnforcementHealthCoordinator.swift#L91) can mark a restored active Commitment healthy solely from a valid checkpoint. [Daemon startup](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/Retreat/RetreatDaemon/main.swift#L312) signals readiness before arming completes. In the probe, health was green with no validation and the enabled flag still false. [verifyEnforcement(of:)](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatAuthority/EnforcementValidator.swift#L212) ignores its Scope argument.

A file write gives no evidence of adoption. [EnforcementDirectiveWatcher.start](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatFiltering/EnforcementDirectiveWatcher.swift#L73) reads before registering and silently returns if the directory cannot be opened. Starting it before the directory existed missed the subsequent publication until an explicit reload. Directory replacement is another risk. [FilterDataProvider](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/Retreat/RetreatFilter/FilterDataProvider.swift#L45) logs the watcher's health locally. The provider retains the last Scope when the file disappears. The directive has an expiry for the diagnostic probe only.

**Change.** Give every publication a persistent revision, including probe changes and idle. Scope generation restarts at 1 on every Commitment. Add a Commitment ID, schema and provider build. Establish the watch, reread after registration, reopen on replacement, retry on failure and periodically reconcile while active. Reject older deliveries. Use one writer for Scope and probe changes. The current lock protects individual accesses to `DeliveredScope`, leaving the comparison, file write and bookkeeping free to interleave.

Run a signed prototype that confirms application of a revision through a supported macOS channel. Return only the revision, provider instance, build and diagnostic result. Apple's [content filter guidance](https://developer.apple.com/documentation/networkextension/content-filter-providers) describes provider restrictions. Validate the exact Developer ID system extension on every target OS before depending on outbound IPC or writable files. Start from Apple's [macOS filter sample](https://developer.apple.com/documentation/networkextension/filtering-network-traffic). If a reliable receipt is unavailable, use an externally observable challenge tied to the publication and label the narrower result accurately. Never send browsing activity to obtain a receipt.

### 4. A retry can do nothing, and simultaneous checks interfere

**Reproduced.** In [FilterArmingCoordinator](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatAuthority/FilterArmingCoordinator.swift#L283), a successful apply caches the requested state before readback. With readback disabled, a subsequent reapply made no second apply call. The coordinator still considered itself armed. [EnforcementReadinessReport](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatIPC/EnforcementReadinessReport.swift#L81) permits activation on a fresh pass even after the configuration becomes disabled. The [XPC service](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatAuthority/DaemonXPCService.swift#L138) also checks and activates in separate actor calls.

[EnforcementValidator](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatAuthority/EnforcementValidator.swift#L196) can suspend mid-run. I paused two requests inside the connector. The first completed successfully and withdrew the shared probe. The second then reported `connectionNotDropped`. Session startup, onboarding, review and path recovery can all request validation. See Apple's [discussion of actor reentrancy](https://developer.apple.com/videos/play/wwdc2021/10133/).

**Change.** Separate desired configuration, observed configuration, provider state and latest test. Serialize preference operations, reload on [NEFilterConfigurationDidChange](https://developer.apple.com/documentation/networkextension/nefiltermanager), and force a fresh inspection on Retry. Surface denial separately from a transient error and avoid repeatedly prompting. Invalidate proof on a relevant change. Share one in-flight check for the same environment, give it an owner token, and discard obsolete results. Require current evidence at the authority's mutation boundary. Test configuration changes during Review and overlapping setup and recovery requests.

### 5. The network test can both pass incorrectly and fail incorrectly

[URLSessionDiagnosticConnector](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatAuthority/URLSessionDiagnosticConnector.swift#L59) collapses every thrown error into `connectionFailed`. The [verdict table](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatAuthority/EnforcementValidator.swift#L292) accepts that result when the sibling answers. A DNS, TLS or timeout problem specific to the probe can therefore look like a successful drop. The test also uses fixed hosts. With `retreat.computer` in Scope, the classifier correctly dropped the control in my probe. The validator would label two failed connections a network outage.

**Change.** During setup, first establish reachability to both controlled hosts, then apply a short-lived challenge and wait for adoption, then check the blocked and allowed cases with fresh connections. Prefer evidence of the provider's exact diagnostic decision where available. Distinguish cancellation and inconclusive network errors. Choose a control outside the active Scope or return an explicit inconclusive result. Never exempt a selected Website. Keep offline enforcement local. A remote outage should leave an existing Commitment enforcing the last valid Scope. If offline starts are desirable, make them a separate product decision backed by a tested local proof.

### 6. The first sleep can be free, and a missed expiry can last too long

**Reproduced with a fake clock.** [CommitmentClock.tick](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatAuthority/CommitmentClock.swift#L207) charges elapsed time only when the preceding sample was active. I sampled idle, activated for an hour, advanced both clocks by two hours and sampled again. All 3,600 seconds remained. Ordinary activation loses roughly a tick. Sleep before the first active sample makes that gap unbounded. Same-boot daemon restarts also lose elapsed time since the last checkpoint.

**Lifecycle risk.** The [launch daemon plist](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/Retreat/RetreatDaemon/com.redspring.Retreat.daemon.plist#L39) specifies `RunAtLoad` and a Mach service. There is no explicit crash restart policy. With the UI closed there may be no client to create new demand. See [Apple's launchd guidance](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html) and the local `launchd.plist(5)` manual. Combined with the unbounded last Scope, a daemon crash or missed idle publication could leave a Website blocked beyond the End Time. This needs a signed failure test.

**Change.** Record a continuous-time anchor at activation, with a boot identity and remaining duration. Reduce remaining time from the anchor on every command, wake and expiry, and recover elapsed time on the same boot. Preserve the last remaining duration on a new boot if powered-off time should stay excluded. Derive the display date from the remaining duration. Track the 24-hour extension budget independently of mutable calendar dates if the cap is meant to be elapsed time. Schedule the next expiry and periodic checkpoint instead of polling idle every second. Test a supervised crash restart and an independent same-boot expiry bound for the provider. Design the reboot and stale-directive rules together so the provider neither forgets an active Commitment nor blocks forever.

### 7. Setup and recovery can strand a user

- [EnforcementStatus](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/Retreat/Retreat/Enforcement/EnforcementStatus.swift#L129) already treats an aged pass as idle. That addresses the specific symptom in [issue 95](https://github.com/redspringxyz/retreat/issues/95). A *failed* idle validation is different. It disables Start. [DaemonSession](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/Retreat/Retreat/Lifecycle/DaemonSession.swift#L91) checks on connection, and the health coordinator ignores idle path changes. The banner promises automatic checks but has no Retry action. A persistent connection can stay stuck after Wi-Fi returns.
- **Reproduced.** [CommitmentAuthority.Snapshot](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatAuthority/CommitmentAuthority.swift#L321) excludes readiness. An enabled change, failed validation and later successful validation generated zero observer events. Explicit requests can still receive the new state.
- [OnboardingModel](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/Retreat/Retreat/Onboarding/OnboardingModel.swift#L182) treats anything except setup-incomplete as proof. This includes unverified enforcement. On resumption with approvals it can mark a test passed without a passing result. [RetreatApp](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/Retreat/Retreat/RetreatApp.swift#L279) requests extension activation from a window task while onboarding can also submit it. The delegate always chooses replacement.
- [DaemonRegistration.rebootstrap](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatIPC/DaemonRegistration.swift#L143) tries unregister followed by register after a qualifying connection error in both readiness paths. An enabled registration and a local executable cannot establish that the running daemon is idle. Apple's [unregister contract](https://developer.apple.com/documentation/servicemanagement/smappservice/unregister%28%29) includes stopping a running service. The registration also may refer to an earlier bundle layout, as reported in [issue 79](https://github.com/redspringxyz/retreat/issues/79).

**Change.** Give the app explicit states for connecting, needs consent, ready to review, checking, unavailable, active and expired. Track completed setup separately from current readiness. Keep the collection accessible through transient failures. Offer **Check Again** and, where appropriate, **Open System Settings**. Retry on connectivity restoration with backoff only while a check is needed. Report the actual test and its age. Render a lost daemon connection immediately with the last known state marked stale. Preserve a user's selection through a retry.

Use one setup coordinator. Inspect [system extension properties](https://developer.apple.com/documentation/systemextensions/ossystemextensionproperties) including enabled state, version and pending approval before deciding whether to activate. Coalesce requests and ignore callbacks for obsolete ones. Use [SMAppService.openSystemSettingsLoginItems()](https://developer.apple.com/documentation/servicemanagement/smappservice) for the login-items pane in place of the hardcoded URL. Offer tested manual paths for the extension and network filter. Keep a neutral fallback for unknown OS versions. Require positive idle evidence for disruptive repair. If the daemon is unreachable, offer non-destructive diagnostics and a guided recovery path.

## What can actually be blocked?

The [README](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/README.md#L3) and [homepage](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/site/src/pages/index.astro#L58) promise every browser and app. [FlowEvidence](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatFiltering/NEFilterFlow+Evidence.swift#L40) depends on available URL, hostname and address metadata. Apple limits [remoteHostname](https://developer.apple.com/documentation/networkextension/nefiltersocketflow/remotehostname) to flows from name-based APIs. [EvidenceBoundedPolicy](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatFiltering/EvidenceBoundedPolicy.swift#L65) releases ambiguous flows, and the [classifier](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatFiltering/FlowClassifier.swift#L147) eventually releases nameless ones. The 4 KiB peek rereads metadata and checks associations. It does not extract a name from the bytes. One observed name for an IP cannot establish that a different nameless connection to that IP belongs to the same site.

The provider also releases allowed connections and keeps no registry for revisiting them. Scope changes affect future classifications. An already open connection, cached page or multiplexed session can behave differently from a new navigation. No claim here that a particular browser always escapes or always works.

| Approach | Benefits | Limits and decision |
| --- | --- | --- |
| **A. Keep the socket filter and measure it first** | Preserves macOS 15 support, native client coverage and local matching. Lowest migration cost. | Measure missed and unrelated drops separately. Prototype [updating a socket verdict](https://developer.apple.com/documentation/networkextension/nefilterdataprovider/update%28_%3Ausing%3Afor%3A%29) for eligible, retained flows. Verify lifecycle, memory and latency on hardware. Do not assume a fully released flow can be reclaimed. |
| **B. Add a browser-level complement where tests show gaps** | Browser navigation can supply a hostname even when pooled connections hide it. A companion can explain a blocked page. | Extra browser permissions, installation and maintenance. Use the same revisioned Scope, minimize data and keep native enforcement independent. Prototype one problematic browser first. |
| **C. Evaluate Apple's newer URL filter for 26+** | Apple handles matching for WebKit and URLSession traffic. | [TN3134](https://developer.apple.com/documentation/technotes/tn3134-network-extension-provider-deployment) gives the deployment floor. The [URL filter design](https://developer.apple.com/documentation/networkextension/url-filters) uses a Bloom filter and private information retrieval service, with voluntary participation by other clients. Poor fit for short personal lists and offline use unless new measurements justify that cost. |
| **D. Change packaging for stronger persistence** | An independently installed, signed helper can keep state and own cleanup when the UI bundle is missing. | [Issue 97](https://github.com/redspringxyz/retreat/issues/97) reports loss of enforcement on deletion. [Apple ties the extension to its containing app](https://developer.apple.com/documentation/systemextensions/installing-system-extensions-and-drivers). A package moving only the daemon does not preserve the filter. It adds migration, update and orphan cleanup responsibilities. |

**Recommendation.** Ship A with accurate coverage language. Consider B after measuring failures. Avoid a broad IP or hosts-file fallback for shared hosting. If survival of deliberate removal is essential, evaluate a separately managed installation with an explicit administration and removal model. For the consumer app, describe what survives quitting, reboot, approval revocation and deletion separately. Update the Settings resistance claim and the review label “Blocking verified” to match the actual proof, for example “Test connection blocked”.

## Code structure for incremental changes

Keep the pure domain types, positive selection, immutable Scope snapshot, typed XPC vocabulary and existing test doubles. Keep the provider's synchronous classification path free of actor hops and disk access. The main simplification is to make fewer places responsible for sequencing effects.

| Responsibility | Proposed owner | First extraction |
| --- | --- | --- |
| Decide and persist | `CommitmentAuthority` actor plus pure `CommitmentAuthorityMachine` | Put readiness, command ID, timing, maintenance exclusion and mutation in a single serialized command path. Return a versioned snapshot and explicit pending work. |
| Apply and verify | One daemon coordinator | Own all preference operations, pending publication, active diagnostic task and receipt comparison. Feed typed results back to the authority. Remove synchronous file writes from general observer callbacks. |
| Connect | `DaemonSession` and the XPC transport | Own retries, connection identity and an ordered initial snapshot plus stream. Treat reply timeout as an unknown outcome. Reconcile by command ID before retrying. |
| Present | A small `@MainActor @Observable` app model with feature-specific drafts | Feed one snapshot to window, menu, notifications and updates. Move strengthen drafts, countdown formatting and notification edges out of the 652-line active model. Give sheets an explicit identity and owned value. |
| Adapt macOS APIs | Thin ServiceManagement, SystemExtensions, NetworkExtension and Sparkle adapters | Centralize availability and policy translation. Share one readiness client between onboarding and review. Keep production delegates in contract tests. |

Use **two counters**. A status revision orders UI snapshots even when only readiness changes. A directive revision advances only when provider input changes. Pair the former with a daemon instance ID and the latter with persistent state. Scope generation counts additions within one Commitment. Keep it for that purpose. Avoid ordering by wall time.

The [client](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatIPC/XPCCommitmentAuthorityClient.swift#L205) currently forgets the live connection on either callback without checking the sender. A delayed event from a previous connection can discard the next one. Similarly, [ActiveCommitmentModel.apply](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/Retreat/Retreat/ActiveCommitment/ActiveCommitmentModel.swift#L228) accepts any reply or push. Add tests for old invalidation after reconnect, an older status reply after a newer push and a lost reply after durable activation. Add a protocol range, build, schema and capabilities to a backward-compatible status response. Test old UI/new daemon and the reverse with saved wire fixtures.

Use SwiftUI [Observation and model ownership](https://developer.apple.com/documentation/swiftui/managing-model-data-in-your-app) for views. The existing package uses Swift 6 tools while Xcode targets select Swift 5 mode. Fix the nine distinct isolation warning sites, set explicit actor boundaries where delegates cross queues, and build with complete concurrency checking before moving targets to Swift 6 one by one. Keep the `StagedPresentation` compiler workaround until an optimized build on each supported toolchain passes without it. [Issue 85](https://github.com/redspringxyz/retreat/issues/85) did not reproduce with the workaround.

### Other improvements worth bundling with nearby work

- **Keep the Mac responsive.** [CollectionStore](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatStorage/CollectionStore.swift#L67) loads and rewrites whole JSON documents on the main actor. [JSONFile](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatStorage/JSONFile.swift#L80) moves the primary away before promoting the temporary copy. Keep JSON until profiling justifies a database. Serialize file operations off the main actor, coalesce multi-edit saves, show pending and failed writes, preserve newer schemas read-only and use atomic replacement with recoverable backup.
- **Reduce unsolicited network work.** [Favicons](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/Retreat/Retreat/Collection/Favicons.swift#L153) can fetch a homepage and follow icon links for a listed Website. Size checks happen after full downloads. Prefer local initials by default or an explicit remote-icon preference. Bound concurrency and streamed bytes, downsample images and isolate test caches. The UI scenery uses sample Websites but shares the real favicon cache.
- **Measure provider overhead.** [FlowClassifier](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatFiltering/FlowClassifier.swift#L191) rebuilds the matcher on each classification during a live probe. [NameAddressAssociations](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatFiltering/NameAddressAssociations.swift#L94) can scan and sort the table under the hot lock at capacity. Rebuild only on revision or probe expiry. Benchmark eviction, idle retention and the metadata-only peek. Verify the [pass and peek byte counts](https://developer.apple.com/documentation/networkextension/nefilterdataverdict/init%28passbytes%3Apeekbytes%3A%29) with split callbacks. The current adapter passes cumulative offset plus length as the new pass count.
- **Recover safely from partial operations.** Make uninstall single-flight, coordinate it with the same idle reservation as updates and stop on a failed prerequisite. [UninstallCoordinator](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/Retreat/Retreat/Uninstall/UninstallCoordinator.swift#L150) continues through collection deletion after deactivation problems. [PrivilegedUninstall](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/RetreatCore/Sources/RetreatAuthority/PrivilegedUninstall.swift#L176) continues deleting records after job unload failure. Preserve data and report which step needs attention.
- **Protect release history.** [publish-appcast.sh](https://github.com/redspringxyz/retreat/blob/29c50d6128ea94c32dca5046336fd3281f5f3d9d/Scripts/publish-appcast.sh#L118) treats any fetch error as an empty feed. Require explicit first publication, fail on transport errors, and check every prior build remains in the merge. The live channel link still names the previous host, although the build 4 enclosure uses the current one. Verify existing clients can still reach their original feed before retiring domains.

## macOS compatibility and shipping plan

Keep 15.0 as the provisional minimum. Both [Package.swift](../../RetreatCore/Package.swift) and [Xcode](../../Retreat/Retreat.xcodeproj/project.pbxproj) specify it. The existing archive's app, daemon and both embedded extension copies agree on 15.0 and build 4. Lowering the minimum adds a separate approval and UI test burden. Raise it only with evidence of an unfixable gap, or explicitly narrow support to the oldest point release that can be verified.

Apple lists [Sequoia 15, Tahoe 26 and Golden Gate 27](https://support.apple.com/en-us/109033). Track [macOS release notes](https://developer.apple.com/documentation/macos-release-notes) separately from Xcode changes. Building once with a newer SDK and running those same signed bits on each OS isolates runtime differences. Rebuilding for a second compiler and testing on the same Mac isolates compiler and linked-SDK differences.

| Lane | Where | Required checks |
| --- | --- | --- |
| Every PR | Pinned compatible Xcode on 15 and a current toolchain on a supported recent host | SwiftPM and hosted app tests, optimized unsigned universal build, real Sparkle delegate selectors, wire fixtures, concurrency diagnostics. Record exact OS, SDK, compiler and dependency versions. |
| Windowed smoke | Clean test account on 15, 26 and 27 | Hermetic setup, approval refusal, reconnect, add a Website, review, strengthen, expiry during a sheet, keyboard access, menu-only login, narrow window and long lists. Stub the cache, notifications, login item, updater and uninstaller too. |
| Signed release candidate | Oldest supported 15.x, patched 15.x, 26.x and 27.x on compatible Apple silicon, plus a supported Intel Mac if claiming Intel | Install the actual distribution artifact in Applications, exercise grants and revocations, inspect selected provider build, run the scenarios below and remove cleanly. Include standard-user and administrator approval paths. |
| Upgrade and next OS | Previous production release → candidate, older registration layout → candidate, OS upgrade in place, available beta on a separate machine | Preserve collection and approvals where supported. Check old daemon/new app, multiple extension versions, pending reboot, idle repair and deferred update. Mark beta results separately. |

[CI](../../.github/workflows/ci.yml) currently runs one macOS 15 job, uses the runner's Xcode default and skips UI tests. Keep that fast suite. Add the optimized build first. Expand the [window chrome smoke test](../../Retreat/RetreatUITests/WindowChromeUITests.swift) once the fixture cannot affect real settings or caches. Keep privileged tests on disposable test Macs or clean VM snapshots with explicit macOS approvals. Retest sleep, wake and real network changes on hardware.

### Signed acceptance scenarios

1. **Fresh start.** Deny each permission independently and grant it later, with and without relaunch. Expect one explanation and one working recovery action for each missing prerequisite. Repeat offline, then restore connectivity. Confirm setup stays complete after a passing test ages out.
2. **Actual coverage.** For Safari, Chrome, Firefox, URLSession, Network.framework and curl, compare cold and already open sessions against the controlled apex, selected child, nested child and allowed sibling in [Infra/blocktest](../../Infra/blocktest/wrangler.jsonc). Separate cached content from a fresh request. Test IPv4/IPv6, HTTP/2 reuse, HTTP/3 where negotiated, VPN changes, encrypted DNS and an unaffected shared-IP site. Repeat on strengthening and after expiry.
3. **Persistence and timing.** Quit the UI, log out, sleep immediately after activation, cross expiry asleep, restart the daemon and provider separately, reboot with time remaining and exercise a clock jump. Confirm the Scope and remaining duration, and verify that access returns without reopening the UI.
4. **Faults.** Inject full disk, interrupted replacement, corrupt latest checkpoint, absent and replaced directive directory, lost reply and simultaneous validations in isolated fixtures. Require one externally visible decision, no false healthy state, no silent Scope loss and bounded recovery.
5. **Maintenance.** Exercise manual update, staged update on quit, interrupted installation, another user session starting a Commitment, failed uninstall prerequisites and reinstall. Unknown authority state must prevent destructive work.

Record time to first successful check, time from accepted change to observed filtering, time to release after expiry, false drops, missed drops, and CPU and memory under load. Start with a baseline per OS. Block release for any silent loss of an acknowledged change, healthy report after contradictory evidence, unrelated control drop or indefinite block. Keep diagnostics local and limited to build numbers, revisions, timing, reason codes and synthetic test outcomes. Exclude real domains, addresses and browsing history.

## Suggested first pull requests

1. **Contain update risk.** Correct Sparkle binding and policy, add selector and optimized build checks, disable disruptive repair on unknown status. Verify on a disposable signed upgrade pair.
2. **Make the authority's answer durable.** Add the command and revision fields compatibly, move validation into the mutation, implement write-failure semantics, protect the latest change and anchor elapsed time. Use the restart, sleep and corruption probes as regression cases.
3. **Make delivery observable.** Add one publication path, reliable watcher registration, expiry handling and a signed provider receipt experiment. Show saved, applying and Degraded states truthfully.
4. **Unify readiness and UI recovery.** Share concurrent diagnostics, invalidate stale evidence, push readiness changes, surface Retry and extract the common session model. Cover out-of-order replies and approval changes.
5. **Publish the coverage results.** Make the browser and OS matrix a release artifact. Use it to choose any additional browser integration, update product copy and decide whether the installer work is worth its operational cost.

## Reproduce the component observations

Run from the repository root with Xcode selected. The copy avoids edits to the package and uses its existing test doubles. The probes never install or contact the system daemon. They document the baseline at the reviewed commit. For permanent regression tests, assert the corrected outcomes in the owning test suites.

```sh
review_dir="$(mktemp -d)"
git archive 29c50d6 RetreatCore | tar -xf - -C "$review_dir"
review_dir="$review_dir/RetreatCore"
cp docs/research/ReviewTests.swift "$review_dir/Tests/RetreatAuthorityTests/"
swift test --package-path "$review_dir" --filter ReviewTests
```

The ordinary checks used for this review were as follows.

```sh
swift test --package-path RetreatCore
xcodebuild -project Retreat/Retreat.xcodeproj -scheme Retreat \
  -destination 'platform=macOS,arch=arm64' -skip-testing:RetreatUITests \
  CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" test
xcodebuild -project Retreat/Retreat.xcodeproj -scheme Retreat \
  -configuration Release -destination 'generic/platform=macOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" build
```
