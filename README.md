# Retreat

Choose websites or groups and a duration of up to 24 hours. Retreat uses
the macOS content filter to block new connections it can associate with
those domains across apps. Cached pages, existing connections and traffic
that hides the hostname can still get through. During a **Commitment** you
can add websites or time. Retreat has no control to end it early.

- macOS 15 or later
- MIT licensed
- Website: [retreat.computer](https://retreat.computer)

## How it works

Retreat runs as three processes. The UI never enforces anything; the daemon
decides:

| Component | What it is | What it holds |
|---|---|---|
| `Retreat.app` | The SwiftUI app: main window, menu bar extra, Settings, onboarding | No Commitment authority; it renders `DaemonStatus` and sends requests |
| `RetreatDaemon` | A root `launchd` daemon (SMAppService) | The sole authority: Commitment state, durable records, timing, filter arming, the uninstall refusal |
| `com.redspring.Retreat.filter.systemextension` | A `NEFilterDataProvider` network extension (the `RetreatFilter` target) | Enforcement: drops flows attributed to the Scope; keeps no history |

The logic lives in the `RetreatCore` Swift package so `swift test` proves it
without signed binaries:

- **`RetreatCore`**: domain model (Website, Group, Commitment, Scope), I/O-free
- **`RetreatStorage`**: the app-side collection store (atomic JSON)
- **`RetreatIPC`**: the XPC vocabulary both sides share
- **`RetreatAuthority`**: the daemon's state machine, clock, durable-state ladder, health machine, validator
- **`RetreatFiltering`**: the filter's decision rules (evidence-bounded attribution)

Start reading at [CONTEXT.md](CONTEXT.md) (the canonical glossary), then
[docs/design/ui-spec.md](docs/design/ui-spec.md) and the enforcement docs
under [docs/enforcement/](docs/enforcement/).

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
- **Release pipeline:** `./Scripts/release.sh` archives, re-signs inside-out,
  builds the DMG, notarizes, and staples. See
  [docs/distribution.md](docs/distribution.md); the profiles and credentials
  it needs are documented in the script header and `Signing/README.md`.

### Toolchain gotchas

- CI runs on macOS 15 with Xcode 26.3 and macOS 26 with Xcode 26.6.
  Both jobs run package and hosted tests, then build the universal Release
  configuration with complete Swift concurrency diagnostics. Check the
  [macOS 15 image](https://github.com/actions/runner-images/blob/main/images/macos/macos-15-Readme.md)
  and [macOS 26 image](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-Readme.md)
  when updating Xcode pins.
- The app and hosted test targets use matching main actor isolation.
- swift-testing on this toolchain can mis-evaluate `#expect` through optional
  chaining; unwrap with `try #require` first.
- Hosted tests use a bare `TestHostApp`. Run `RetreatUITests` on an isolated
  windowed test account. The debug-only `-UITestScenery` fixture uses a
  temporary collection and fake approvals. `-UITestOfflineSetup` adds a failed
  network check followed by a successful retry.
- See the [reliability review](docs/research/reliability-review.md),
  [diagnostic checks](docs/enforcement/validation.md) and
  [update walkthrough](docs/design/updates.md) for signed testing.

## Contributing## Contributing

Branch, open a PR, keep CI green, and get a review. Update PR branches by
rebasing onto `main`; no merge commits.

A few conventions apply to all code:

- **Use the canonical terms** in code, tests, copy, and PR text. They are
  Website, Group, Commitment, Scope, End Time, and Degraded; `CONTEXT.md`
  lists the rejected synonyms. Copy lives in `*Copy` enums so sweep tests can
  read every sentence.
- **Don't add ways to weaken a Commitment.** There is no API, XPC operation,
  UI control, or script path that stops, pauses, shortens, or shrinks an
  active Commitment. Enumeration tests (`DaemonOperation`, `StrengthenVerb`,
  …) enforce this by construction; don't add a gated exception where a
  missing method will do.
- **Report status honestly.** Status language reflects evidence ("can't
  verify", never "failed" or "off"); stubs default to *not proven*; `nil`
  from the daemon means "no answer", which refuses rather than permits
  (except where failing open is the documented choice).

Some design decisions are still open and tracked in the issues. Don't
resolve one in a PR; raise the question on its issue instead.
