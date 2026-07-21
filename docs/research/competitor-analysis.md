# Competitor analysis: Cold Turkey Blocker and SelfControl

Research date: 2026-07-21. This note uses first-party product pages, help material, release notes, and the SelfControl repository. “Observation” reports what those sources show; “Inference for Retreat” is product interpretation, not a competitor claim.

## Executive comparison

| Dimension | Cold Turkey Blocker | SelfControl |
| --- | --- | --- |
| Core model | Multiple named blocks combining websites, exceptions, apps, schedules, locks, and optional breaks. | One intentionally narrow flow: edit a domain list, choose a duration, start an irreversible block. |
| Blocking posture | Defense in depth around browser extensions and a privileged desktop component: locked blocks resist extension removal, uninstallation, unsupported browsers, time changes, Activity Monitor, and other documented escape routes. | System-level `/etc/hosts` plus `pf` firewall rules maintained by a privileged daemon; survives app deletion and restart, but VPNs are unsupported and the wall-clock design exposes a documented clock-change bypass risk. |
| Timing | Continuous, one-shot timed, weekly scheduled, and auto-started blocks; many lock and break variants. | On-demand duration only (normally up to 24 hours); no built-in future or recurring schedule. |
| UI shape | Broad desktop control panel with Overview, Blocks, Statistics, and Settings, plus browser extensions and a menu/tray surface. | Small native AppKit window, separate list editor, timer window, Preferences, Dock countdown; no menu-bar utility surface in the inspected source. |
| Commercial boundary | Free website blocking, exceptions, timed blocks, and statistics; Pro unlocks app blocking, schedules, all locks, breaks, passwords, and user selection. | Free, open source, GPL-3.0; no paid tier. |
| Main tradeoff | Strong and comprehensive, but configuration breadth and browser-specific defenses create complexity. | Exceptionally legible commitment ritual, but materially weaker against several system/network workarounds and unsuitable for automatic routines. |

## Cold Turkey Blocker

### Feature and domain model — explicit facts

Cold Turkey organizes configuration as multiple named **blocks**. A block may contain websites, block-specific website exceptions, and applications; it can be enabled continuously or on a weekly schedule, given a break policy, locked, renamed, duplicated, imported/exported, and assigned to selected users. Blocks are independent: an exception in one does not override another active block. The primary navigation is **Overview**, **Blocks**, **Statistics**, and **Settings**; Overview summarizes active/upcoming blocks and break state, while Blocks is the main configuration area. ([user guide](https://getcoldturkey.com/support/user-guide/))

Website matching ranges from broad to granular: a bare domain covers its pages and subdomains; paths target portions of a site; `*` provides URL/search wildcards; `*.*` blocks the entire internet; categories can be imported; and YouTube channels can be blocked or selectively allowed. Exceptions belong to an individual block and can support an allow-everything-except workflow when paired with `*.*`. The app also supports macOS `.app` bundles, folders, and binaries. ([features](https://getcoldturkey.com/features/), [website and exception guide](https://getcoldturkey.com/support/user-guide/))

Timing is deliberately richer than “start for N minutes.” A block can be continuous or placed on a drag-to-create weekly calendar; a scheduled interval can be edited in five-minute increments and copied across days. Auto-start can trigger once, at a time of day, on sign-in/wake, or at the next scheduled interval. Locks include timer, time range, random/custom text, delay, schedule, restart, and password. Break policies include Pomodoro, usage allowance, reward, random/custom text, delay, and a limited number of sessions. ([features](https://getcoldturkey.com/features/), [release notes](https://getcoldturkey.com/news/))

### Blocking strength and tamper resistance — explicit facts

Installation requires administrator rights and browser extensions. During a locked block, Cold Turkey says it prevents its uninstaller from completing, requires supported-browser extensions to remain enabled, disables selected blocking settings, and prevents Brave Tor windows, guest browsing, and other documented circumvention paths. Strictness settings can close supported browsers if their extension crashes or is killed, block unsupported browsers, prevent changes to time/date settings, block Activity Monitor on macOS, and block the installer itself. A configurable grace period governs how quickly a browser is blocked after its extension is disabled. ([installation and locking guide](https://getcoldturkey.com/support/user-guide/), [support FAQ](https://getcoldturkey.com/support/))

This is an actively maintained adversarial surface rather than a finished guarantee. The March 2026 release fixed browser-detection, sleep, scheduled-lock, and time-range defects; the May 2025 release added unspecified anti-tampering mechanisms; and browser support is enumerated per platform. Safari is supported but lacks block-page features, while Orion lacks usage-based breaks. ([release notes](https://getcoldturkey.com/news/), [system requirements](https://getcoldturkey.com/support/system-requirements/))

Cold Turkey stores settings and statistics locally, can export/delete statistics, and can count incognito activity. The company explicitly declines mobile platforms because the OS cannot make this class of app hard to delete. ([features](https://getcoldturkey.com/features/), [support FAQ](https://getcoldturkey.com/support/))

### UI, menu surface, and onboarding — observations

The official guide’s screenshots show a dense custom control-panel UI: a dark left rail, green selection/action color, horizontal sub-tabs, list rows with inline state, and large modal editors for content, schedules, locks, and breaks. The schedule is a seven-column week grid with direct manipulation; lock types are exposed as tabs. The information architecture is understandable, but the same “block” row carries content, enablement, schedule, break, lock, users, rename, duplicate, delete, and import/export concerns. ([official overview screenshot](https://getcoldturkey.com/assets/img/support/user-guide/overview.png), [blocks screenshot](https://getcoldturkey.com/assets/img/support/user-guide/blocks-overview.png), [scheduler screenshot](https://getcoldturkey.com/assets/img/support/user-guide/scheduler.png))

Cold Turkey normally leaves its UI in the system/menu tray, can start blocks from that system menu, and added a hover status window in 2025. The browser extension also surfaces block/break status and can add sites. This creates useful “glance and act” surfaces outside the main app, though the documentation does not show a current macOS-native menu-bar design in detail. ([settings guide](https://getcoldturkey.com/support/user-guide/), [release notes](https://getcoldturkey.com/news/))

Onboarding is operational: download a `.pkg`, approve admin installation, then install an extension for each detected browser and enable incognito permissions. Missing extensions cause a visible warning and can reopen the extension-install dialog. Pro activation adds a product-key step. This is honest about dependencies, but it is permission-heavy before the first successful block. ([installation guide](https://getcoldturkey.com/support/user-guide/))

The app offers light/dark/system themes and command-scroll text scaling, but the inspected official sources do not document VoiceOver behavior, keyboard traversal, reduced motion, or other accessibility conformance. Release notes say the interface itself was still the exception to native arm64 support in February 2026, which is evidence of a cross-platform/legacy implementation constraint rather than a native SwiftUI surface. ([release notes](https://getcoldturkey.com/news/))

### Free and paid boundary — explicit facts

Free includes website blocking, website exceptions, timed blocks, and statistics, plus a seven-day Pro trial. Pro is a lifetime purchase for the buyer’s personal computers and adds application blocking, scheduled blocks, an application password, all locking features, custom user selection, and breaks/allowances. ([pricing](https://getcoldturkey.com/pricing/))

## SelfControl

### Feature and domain model — explicit facts

SelfControl’s shipped proposition is radically smaller: enter domains in a blocklist, choose a duration, and press **Start Block**. The current official download is version 4.0.2 for macOS 10.10+, and the project is free/open source under GPL-3.0. The app says an active block survives both restart and deletion of the application. ([official site](https://selfcontrolapp.com/), [repository README](https://github.com/SelfControlApp/selfcontrol/blob/master/README.md#about))

The list can operate as a blocklist or allowlist. Entries can include domain names, IP/CIDR values, `*`, and ports such as `*:6881`; the allowlist mode blocks all other internet traffic, not only web pages. Lists can be saved/opened as reusable `.selfcontrol` documents, but the everyday UI retains a single current list rather than Cold Turkey’s library of independently active named configurations. ([FAQ](https://github.com/SelfControlApp/selfcontrol/wiki/FAQ), [allowlist warning in source](https://github.com/SelfControlApp/selfcontrol/blob/master/DomainListWindowController.m#L255-L294))

The normal duration control tops out at 1,440 minutes (24 hours), and the first-run guide historically describes 15 minutes through one day; longer blocks are intentionally hidden because a mistaken long commitment can be costly. While a block is running, the timer window allows the user to **add** sites and **extend** time, but not remove entries or shorten the deadline; additions are disabled for allowlist blocks. There is no built-in scheduled or recurring block, though command-line automation and third-party schedulers are documented. ([duration source](https://github.com/SelfControlApp/selfcontrol/blob/master/SCDurationSlider.m#L35-L47), [timer-window source](https://github.com/SelfControlApp/selfcontrol/blob/master/Base.lproj/TimerWindow.xib#L33-L88), [FAQ](https://github.com/SelfControlApp/selfcontrol/wiki/FAQ))

### Blocking strength and limits — explicit facts

SelfControl combines two system-level mechanisms: it writes block entries into `/etc/hosts` and installs outbound TCP/UDP rules in a dedicated macOS `pf` anchor. A privileged daemon retains block state and checks integrity; every 15 seconds it checks whether the firewall/hosts markers remain and reinstalls compromised rules. This architecture explains why quitting, restarting, or deleting the front-end app does not normally end a block. ([block manager](https://github.com/SelfControlApp/selfcontrol/blob/master/Block%20Management/BlockManager.m#L49-L126), [hosts implementation](https://github.com/SelfControlApp/selfcontrol/blob/master/Block%20Management/HostFileBlocker.m), [packet-filter implementation](https://github.com/SelfControlApp/selfcontrol/blob/master/Block%20Management/PacketFilter.m), [daemon integrity check](https://github.com/SelfControlApp/selfcontrol/blob/master/Daemon/SCDaemonBlockMethods.m#L275-L385))

That integrity design chooses recoverability over absolute tamper resistance. If active-block metadata disappears, the daemon removes residual rules to avoid a permanent block; a separate tampering-detection response is commented out because it produced false positives. A sufficiently privileged attacker therefore has an intentional safety seam to target. ([daemon checkup source](https://github.com/SelfControlApp/selfcontrol/blob/master/Daemon/SCDaemonBlockMethods.m#L288-L312))

The strength claim has important boundaries. The maintainer confirmed a system-clock-forward bypass for SelfControl 3.0.3; current source still compares the saved end date to wall-clock time, so the same risk appears to remain, although this research did not execute the bypass against 4.0.2. The FAQ also says VPNs are incompatible, Firefox DNS-over-HTTPS can make blocks unreliable unless the browser is restarted, and IP/server-based blocking can overblock unrelated sites sharing infrastructure. The project itself says nothing is invincible. ([clock-bypass issue](https://github.com/SelfControlApp/selfcontrol/issues/699), [current expiry check](https://github.com/SelfControlApp/selfcontrol/blob/master/Common/Utility/SCBlockUtilities.m#L53-L63), [FAQ](https://github.com/SelfControlApp/selfcontrol/wiki/FAQ))

### UI, app surface, and onboarding — observations

The official screenshot shows a compact native macOS window with one primary **Start Block** button, one duration slider, a terse “Blocking … and N others” summary, and an **Edit Blocklist** button. Active state moves to a small timer window with a large countdown, **Add to Blocklist**, **Extend Block Timer**, and **View Blocklist**. Preferences are similarly narrow: completion sound, floating timer, Dock countdown, update/error-reporting options, and advanced network/list options. ([official screenshot](https://github.com/SelfControlApp/selfcontrol/raw/master/.github/docs/screenshot.png), [timer-window XIB](https://github.com/SelfControlApp/selfcontrol/blob/master/Base.lproj/TimerWindow.xib), [general preferences XIB](https://github.com/SelfControlApp/selfcontrol/blob/master/Base.lproj/PreferencesGeneralViewController.xib), [advanced preferences XIB](https://github.com/SelfControlApp/selfcontrol/blob/master/Base.lproj/PreferencesAdvancedViewController.xib))

It uses AppKit system controls, standard macOS windows/sheets, document commands (`Cmd-O`, `Cmd-S`), a Preferences window, a Dock badge countdown, system colors, and twelve localizations. The inspected source has no `NSStatusItem`/menu-bar app implementation; status is window- and Dock-centric. Some preference views use fixed frames and the project does not publish an accessibility statement, so native controls are a positive baseline but not proof of complete VoiceOver or text-scaling support. ([main window source](https://github.com/SelfControlApp/selfcontrol/blob/master/Base.lproj/MainMenu.xib), [preferences source](https://github.com/SelfControlApp/selfcontrol/blob/master/Base.lproj/PreferencesGeneralViewController.xib), [README](https://github.com/SelfControlApp/selfcontrol/blob/master/README.md))

First launch presents a short quick-start guide: edit the blocklist, choose a duration, press Start, and authorize the privileged operation. The app also warns before the first block of eight hours or more and recommends testing with a shorter block because it cannot be undone. This is unusually aligned with the product’s risk model. ([first-run guide](https://github.com/SelfControlApp/selfcontrol/blob/master/FirstTime.rtf), [long-block warning source](https://github.com/SelfControlApp/selfcontrol/blob/master/AppController.m#L125-L161))

## Inferences for Retreat

1. **Make “commitment” a first-class state transition.** SelfControl’s strongest product idea is not its slider; it is the unambiguous point after which the policy can only become stricter. Retreat should show exactly what will be blocked, when it will end, and which escape protections are active, then require a deliberate confirmation. Onboarding should test enforcement before allowing a real Commitment.

2. **Separate reusable configuration from active commitment.** Cold Turkey’s overloaded “block” mixes list, schedule, break, lock, and runtime state. Retreat instead maintains one reusable **Website** collection organized by **Groups**; starting a **Commitment** resolves the chosen Groups into a frozen **Scope** with a finite **End Time**.

3. **Treat the menu bar as a status/launch surface, not a second settings app.** It should answer: “Am I protected?”, “until when?”, “which Groups or All Websites?”, and “start or strengthen?” Deep Website and Group editing belongs in the main window. SelfControl is too window-dependent; Cold Turkey risks exposing too many operations outside the main hierarchy.

4. **Strong blocking needs defense in depth and an explicit threat model.** SelfControl demonstrates the value of a privileged daemon, host/firewall redundancy, and integrity repair, but also the danger of trusting wall-clock time and network assumptions. Cold Turkey demonstrates defenses against extension removal, alternate browsers, system-time changes, process killing, uninstallation, and settings changes. Retreat should decide which adversary it promises to resist: ordinary impulse, local-admin tampering, VPN/proxy changes, alternate browsers, Safe Mode/recovery, and app deletion are distinct levels.

5. **Browser-specific enforcement is powerful but operationally expensive.** URL paths, searches, YouTube channels, embedded content, and friendly block pages require extensions and per-browser compatibility work. System/network enforcement is broader and survives app deletion but generally understands domains/IPs rather than page semantics. Retreat’s “simple and strong” principle may favor domain-level blocking first, with browser extensions only if a clearly chosen use case justifies the maintenance and onboarding burden.

6. **Preview the concrete Scope.** Cold Turkey’s independent exceptions and overlapping blocks are flexible but can surprise users. Retreat has no temporary exceptions: before activation it resolves selected Groups with union semantics, displays the exact Website Scope and End Time, and requires confirmation.

7. **Do not copy feature breadth by default.** Statistics, Pomodoro, rewards, allowances, charity breaks, device shutdown, app blocking, multi-user controls, schedules, and a CLI are all defensible features, but each widens the product and threat model. Retreat v1 focuses on a Website collection with Groups, one trustworthy manually started Commitment, and a compact menu-bar status and launch surface.

8. **“Native” should include behavior, not only appearance.** SwiftUI can provide system typography, materials, keyboard commands, VoiceOver labels, Dynamic Type-aware layout, reduced-motion behavior, notifications, Settings, and menu-bar conventions. Cold Turkey’s breadth and SelfControl’s aging fixed-frame AppKit views leave room for Retreat to make permission setup, enforcement health, and active-session state feel like coherent macOS concepts.

## Product decisions made after this research

- Retreat targets casual and moderately technical bypass attempts during normal macOS operation, but does not claim invincibility against Recovery Mode, alternate boot environments, MDM, or OS erasure.
- V1 blocks domains and subdomains system-wide, with no URL-level rules or custom browser block pages.
- Exactly one manually started Commitment can be active; it can only gain Websites or extend its End Time and has no in-app emergency release.
- A Commitment is capped at 24 hours from activation in v1 and uses a frozen Scope independent of later collection edits.
- Retreat first enforces the last-known-good Scope and then fails open into a visible Degraded state if no valid Scope can be recovered.
- The detailed rationale lives in [`docs/adr/`](../adr/), and canonical product language lives in [`CONTEXT.md`](../../CONTEXT.md).
