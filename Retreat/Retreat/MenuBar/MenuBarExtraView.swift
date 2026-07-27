import AppKit
import RetreatCore
import SwiftUI

/// Whether this process should have a menu bar at all.
///
/// Read once, at the entry point: a `MenuBarExtra` scene sets up the status bar
/// machinery merely by being declared, so the choice cannot be made inside the
/// scene body. `main.swift` explains what that costs and why.
enum MenuBarVisibility {
    /// XCTest hands every host process the path to its configuration; nothing
    /// else sets this.
    static var isTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}

/// The menu bar item itself, watching the one status source.
///
/// A view rather than an expression in the scene body, and that distinction is
/// load-bearing: reading an `@Observable` model *in a scene* makes every status
/// push invalidate the whole scene graph — window, menu bar and Settings
/// together — and on this app that never settled. Reading it here scopes the
/// dependency to the thing that actually changes, which is the item's label.
struct MenuBarStatusLabel: View {
    /// The same object the window reads (ui-spec §2 principle 6).
    let active: ActiveCommitmentModel

    var body: some View {
        MenuBarLabel(presentation: active.menuBar)
    }
}

/// What sits in the menu bar: Retreat's cairn glyph, plus the remaining time when
/// a Commitment is running (Hard States D2).
///
/// The glyph is a template image, so macOS tints it for the current appearance
/// and inverts it while the item is highlighted — one drawing, correct in light
/// and dark (``MenuBarGlyph``).
struct MenuBarLabel: View {
    let presentation: MenuBarPresentation

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: presentation.glyph.image())
                .renderingMode(.template)
            if let text = presentation.statusBarText {
                Text(text)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
            }
        }
        .accessibilityLabel(presentation.accessibilityLabel)
    }
}

/// The menu itself (ui-spec §12, Hard States D2).
///
/// A window-style extra rather than a plain menu, because ui-spec §11 asks for
/// Degraded to be prominent *in the menu bar too* — "a clearly distinct visual
/// state, not a subtle badge" — and a list of menu items has nowhere to put the
/// amber hatch the window carries.
///
/// Everything on it is either a status line or one of ``MenuBarPresentation``'s
/// entries. There is no control here that is not in that list, and nothing in
/// that list stops, pauses or shortens a Commitment (ADR 0004).
struct MenuBarContentView: View {
    /// The same object the window reads. Not a copy, not a second subscriber —
    /// the two surfaces cannot disagree because there is only one of them
    /// (ui-spec §2 principle 6).
    let active: ActiveCommitmentModel

    let router: MenuBarRouter

    /// The main window's scene identifier. The menu bar can be clicked with no
    /// window on screen, so opening one is part of following almost every entry.
    let mainWindowID: String

    @Environment(\.openWindow) private var openWindow

    private var presentation: MenuBarPresentation { active.menuBar }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if presentation.headline != nil {
                header
                Divider()
            }

            VStack(alignment: .leading, spacing: 1) {
                let items = presentation.items
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0, item.intent.section != items[index - 1].intent.section {
                        Divider()
                            .padding(.vertical, 3)
                    }
                    entry(item)
                }
            }
            .padding(6)
        }
        .frame(width: 260)
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                if presentation.degraded != nil {
                    DegradedMark(diameter: 9)
                }
                Text(presentation.headline ?? "")
                    .font(.system(size: 13, weight: .semibold))
                if let degraded = presentation.degraded {
                    DegradedTag(label: degraded.label)
                }
                Spacer(minLength: 0)
            }

            if let detail = presentation.detail {
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(EdgeInsets(top: 11, leading: 14, bottom: 10, trailing: 14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            // The same hatch the window's Degraded surfaces carry, so the state
            // reads identically in both places (App Map decisions #2 and #6).
            if presentation.degraded != nil { DegradedSurface() }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Entries

    @ViewBuilder
    private func entry(_ item: MenuBarItem) -> some View {
        switch item.intent {
        case .openSettings:
            // Settings is opened by SwiftUI itself; there is no other supported
            // way to reach the Settings scene from a menu bar extra.
            SettingsLink {
                MenuBarEntryLabel(item: item)
            }
            .buttonStyle(MenuBarEntryStyle())
        case .quit:
            // Quit exists (wireframes). It ends the app through the ordinary
            // quit policy — during a Commitment that shows the single,
            // escapable quit dialog — and never touches enforcement
            // (ADR 0013).
            Button {
                NSApp.terminate(nil)
            } label: {
                MenuBarEntryLabel(item: item)
            }
            .buttonStyle(MenuBarEntryStyle())
        default:
            Button {
                follow(item.intent)
            } label: {
                MenuBarEntryLabel(item: item)
            }
            .buttonStyle(MenuBarEntryStyle())
        }
    }

    /// Hands the request to the window and brings it forward.
    ///
    /// The request is *recorded* rather than acted on here, because the window
    /// may not exist yet — and because the decision of where it lands belongs to
    /// ``MenuBarRouting``, which re-reads the status at the moment it is
    /// followed. A start clicked a heartbeat before a Commitment began becomes
    /// strengthening, not a second Commitment (ADR 0006).
    private func follow(_ intent: MenuBarIntent) {
        router.request(intent)
        // Explicit, because clicking a menu bar item does not activate the app:
        // without this the window would come up behind whatever the user is
        // looking at.
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: mainWindowID)
    }
}

/// One row: a title, and the shortcut it answers to, laid out like a menu item.
private struct MenuBarEntryLabel: View {
    let item: MenuBarItem

    var body: some View {
        HStack(spacing: 8) {
            Text(item.title)
                .font(.system(size: 13))
            Spacer(minLength: 0)
            if let key = item.keyEquivalent {
                Text(key)
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(.rect)
    }
}

/// Menu-like highlighting, which a window-style extra does not get for free.
private struct MenuBarEntryStyle: ButtonStyle {
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isHovering || configuration.isPressed
                    ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear),
                in: RoundedRectangle(cornerRadius: 5)
            )
            .onHover { isHovering = $0 }
    }
}

// MARK: - Previews
// Debug-only; none of this ships.
#if DEBUG

/// The four product states side by side, at menu bar size — the contact sheet
/// the acceptance criterion's screenshots are taken from. Setup and Degraded
/// share their glyph. Switch the preview to dark to check the other appearance.
#Preview("Menu bar glyph — four product states") {
    HStack(spacing: 26) {
        ForEach(MenuBarGlyph.allCases, id: \.self) { glyph in
            VStack(spacing: 8) {
                Image(nsImage: glyph.image())
                    .renderingMode(.template)
                Text(glyph.rawValue)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }
    .padding(24)
}

#Preview("Menu — Active") {
    MenuBarContentView(
        active: SampleCollection.activeModel(),
        router: MenuBarRouter(),
        mainWindowID: "main"
    )
}

#Preview("Menu — Degraded") {
    MenuBarContentView(
        active: SampleCollection.activeModel(health: .degraded),
        router: MenuBarRouter(),
        mainWindowID: "main"
    )
}

#endif
