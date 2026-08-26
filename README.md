# Retreat

Retreat makes distracting websites unavailable on your Mac for a period you
choose. You pick Websites (or Groups of them) and a duration up to 24 hours;
Retreat blocks them system-wide, in every browser and every app, until the
End Time. Once a **Commitment** starts, it can only be made stricter: more
Websites, more time, never less, and never ended early, even by the person
who set it up.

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

- CI's Xcode ignores `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`. Every
  UI-target type and test suite states `@MainActor` explicitly. Reproduce
  CI's view locally with `SWIFT_DEFAULT_ACTOR_ISOLATION=nonisolated`.
- That setting belongs on the `Retreat` **and** `RetreatTests` targets, and
  both carry it. If the default isolation reaches only one of them, the build
  links clean and the test host crashes at runtime with every unfinished test
  reported failed at 0.000 seconds. The same seam is why
  `DaemonEnforcementReadinessChecker` states `nonisolated`.
- swift-testing on this toolchain can mis-evaluate `#expect` through optional
  chaining; unwrap with `try #require` first.
- The app entry point is `main.swift` (no `@main`), and unit tests run under
  a bare `TestHostApp`, so nothing automated exercises the composed scene
  graph. Launch the app after composition changes.

## Contributing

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
