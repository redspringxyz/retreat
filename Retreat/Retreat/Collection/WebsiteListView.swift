import RetreatCore
import RetreatStorage
import SwiftUI

/// The one Website list under the sidebar's chosen scope.
struct WebsiteListView: View {
    @Bindable var viewModel: CollectionViewModel

    /// The window's undo stack: reversible removals get ⌘Z, not a dialog.
    @Environment(\.undoManager) private var undoManager

    /// The one focus signal the selection visuals key off. Environment
    /// prominence and `FocusState` both proved unreliable here — each
    /// produced fills and inks reading different states — so the rows derive
    /// everything from selection plus window activity, deterministically.
    @Environment(\.controlActiveState) private var controlActiveState

    /// Selected rows wear the forest while the window is active, and the dim
    /// neutral when it isn't.
    private var selectionIsEmphasized: Bool { controlActiveState != .inactive }

    var body: some View {
        ScrollViewReader { proxy in
            List(selection: $viewModel.selectedDomains) {
                ForEach(viewModel.visibleWebsites) { website in
                    WebsiteRow(
                        viewModel: viewModel,
                        website: website,
                        isInverted: selectionIsEmphasized
                            && viewModel.selectedDomains.contains(website.domain)
                    )
                    .id(website.domain)
                    .tag(website.domain)
                        // The row background draws the warm hairline; the
                        // system's separator would sit beneath it
                        // (screens.html `--w-hair`).
                        .listRowSeparator(.hidden)
                        // The full-row background — margins included — that
                        // covers the system's selection pill entirely, so no
                        // stray system color can flank the fill.
                        .listRowBackground(
                            RowSelectionBackground(
                                isSelected: viewModel.selectedDomains.contains(website.domain),
                                isEmphasized: selectionIsEmphasized
                            )
                        )
                        .listRowInsets(EdgeInsets())
                        // The secondary Group-assignment path drags a row onto
                        // a sidebar Group (App Map decision #5).
                        .draggable(website.domain.name)
                        .contextMenu {
                            Button("Remove") {
                                viewModel.requestWebsiteDeletion(
                                    website.domain,
                                    undoManager: undoManager
                                )
                            }
                        }
                }
            }
            // One quiet list on the content surface — hairline-separated rows,
            // no alternating stripes (screens.html, main window).
            .scrollContentBackground(.hidden)
            .background(Palette.content)
            .onChange(of: viewModel.highlightedDomain) { _, domain in
                guard let domain else { return }
                withAnimation { proxy.scrollTo(domain, anchor: .center) }
            }
            // A fresh add only scrolls its row into view — no flash, no
            // transient note; the row arriving is the confirmation. The
            // highlight is cleared so adding the same domain again scrolls
            // again.
            .task(id: viewModel.highlightedDomain) {
                guard viewModel.highlightedDomain != nil else { return }
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                viewModel.clearHighlight()
            }
            .onDeleteCommand {
                // Multi-select works: reversible removals go together, one ⌘Z
                // brings them all back; a row the running Commitment covers
                // still gets its confirmation.
                viewModel.removeSelectedWebsites(undoManager: undoManager)
            }
            .task(id: viewModel.loadsWebsiteIcons) {
                guard viewModel.loadsWebsiteIcons else { return }
                // Removed Websites leave no icon behind on disk; and a fresh
                // look at the list is a natural moment to retry favicons that
                // missed earlier (a Commitment blocks those very fetches).
                FaviconStore.shared.prune(keeping: viewModel.collectionSnapshot.map(\.domain))
                FaviconStore.shared.retryMisses()
            }
            .onChange(of: viewModel.status.activeCommitment == nil) { _, isIdle in
                // The block that failed those fetches just ended — ask again.
                if isIdle && viewModel.loadsWebsiteIcons { FaviconStore.shared.retryMisses() }
            }
            .overlay {
                if viewModel.visibleWebsites.isEmpty {
                    emptyState
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if viewModel.isCollectionEmpty {
            ContentUnavailableView {
                Label("No websites yet", systemImage: "globe")
            } description: {
                Text("Add a website above — reddit.com, or paste a link.")
            }
        } else if !viewModel.filterText.isEmpty {
            ContentUnavailableView.search(text: viewModel.filterText)
        } else {
            // The mechanics live elsewhere — the rows are in All Websites —
            // so the how-to points there rather than at this empty pane
            // (ADR 0003: groups are labels over one collection).
            ContentUnavailableView {
                Label("No websites in “\(viewModel.selectedSidebarTitle)”", systemImage: "tray")
            } description: {
                Text(
                    "A group collects websites from All Websites. Drag one onto "
                        + "“\(viewModel.selectedSidebarTitle)” in the sidebar, or click "
                        + "the + on a website’s row."
                )
            }
        }
    }
}

/// One website: its domain and its group chips, on one line. Ungrouped is a
/// normal state — nothing on the row marks it (ux-overhaul wireframes).
private struct WebsiteRow: View {
    let viewModel: CollectionViewModel
    let website: Website

    /// True while this row is selected in an active window — the forest fill
    /// — where every ink-and-accent tint inverts to stay legible. Computed by
    /// the list from its own state and passed down, never read from the
    /// environment, so the fill and the ink cannot disagree.
    let isInverted: Bool

    @State private var isShowingGroupPicker = false

    private var tokens: [RetreatCore.Group] { viewModel.groupTokens(for: website) }

    var body: some View {
        HStack(spacing: 10) {
            Favicon(domain: website.domain, enabled: viewModel.loadsWebsiteIcons, isInverted: isInverted)

            // Explicit colors, not the default foreground: the row draws its
            // own selection fill, so it states its own ink — the palette's,
            // inverted to on-accent on the forest fill, and never the
            // system's selected-white.
            Text(website.domain.name)
                .fontWeight(.medium)
                .foregroundStyle(isInverted ? Palette.onAccent : Palette.ink)

            Spacer(minLength: 8)

            ForEach(tokens) { group in
                Chip(label: group.name, isInverted: isInverted)
            }

            Button {
                isShowingGroupPicker = true
            } label: {
                Image(systemName: "plus")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(
                        isInverted ? Palette.onAccent.opacity(0.85) : Palette.muted
                    )
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .help("Add \(website.domain.name) to groups")
            .accessibilityLabel("Add \(website.domain.name) to groups")
            .popover(isPresented: $isShowingGroupPicker, arrowEdge: .bottom) {
                GroupMembershipPopover(viewModel: viewModel, website: website)
            }
        }
        .padding(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The selected row's full fill, placed in `listRowBackground` so it spans
/// the entire row — margins included — and nothing of the system's own
/// selection pill can show beside it. The forest when the row is selected in
/// an active window, the dim neutral when the window is inactive.
///
/// Deliberately fed plain values rather than reading `backgroundProminence`:
/// the environment reported different states to the row background and the
/// row content in the shipping app, which is exactly the fill-under-wrong-ink
/// mismatch this type exists to prevent.
private struct RowSelectionBackground: View {
    let isSelected: Bool
    let isEmphasized: Bool

    var body: some View {
        ZStack {
            Palette.content
            if isSelected {
                if isEmphasized {
                    Palette.accent
                } else {
                    Palette.selectionDim
                }
            }
        }
        // The warm hairline under each row, drawn here because the list's
        // own separators sit beneath this opaque background. The emphasized
        // forest row goes without — a pale rule across the fill reads as a
        // seam.
        .overlay(alignment: .bottom) {
            if !(isSelected && isEmphasized) {
                Divider().paletteHairline().padding(.leading, 10)
            }
        }
    }
}

/// The row's mark on the soft accent square (screens.html `.favi`): the site's
/// own favicon once ``FaviconStore`` has it, the accent-tinted globe until
/// then — and forever, for a site that has none.
private struct Favicon: View {
    let domain: Domain
    let enabled: Bool

    /// On the forest selection fill, where the accent-on-accent square would
    /// disappear. Passed by the row, never read from the environment.
    var isInverted: Bool = false

    private let store = FaviconStore.shared

    var body: some View {
        ZStack {
            if enabled, let icon = store.image(for: domain) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            } else {
                Image(systemName: "globe")
                    .font(.footnote)
                    .foregroundStyle(isInverted ? Palette.onAccent : Palette.accent)
            }
        }
        .frame(width: 24, height: 24)
        .background(
            isInverted
                ? AnyShapeStyle(.white.opacity(0.14))
                : AnyShapeStyle(Palette.accent.opacity(0.09)),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        // Rows are lazy, so only visible Websites ever fetch. The generation
        // in the key re-runs the ask after ``FaviconStore/retryMisses()``.
        .task(id: LoadKey(domain: domain, generation: store.generation, enabled: enabled)) {
            guard enabled else { return }
            await store.prepare(domain)
        }
    }

    private struct LoadKey: Hashable {
        let domain: Domain
        let generation: Int
        let enabled: Bool
    }
}

/// The fast many-to-many assignment: a checklist of every Group, plus a way to
/// make a new one (App Map decision #5).
private struct GroupMembershipPopover: View {
    let viewModel: CollectionViewModel
    let website: Website

    @State private var isNamingNewGroup = false
    @State private var newGroupName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Groups")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 4)

            if viewModel.groups.isEmpty {
                Text("No groups yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
            }

            ForEach(viewModel.groups) { group in
                Toggle(isOn: .init(
                    get: { viewModel.isWebsite(website.domain, inGroup: group.id) },
                    set: { _ in viewModel.toggleGroup(group.id, forWebsite: website.domain) }
                )) {
                    Text(group.name)
                }
                .toggleStyle(.checkbox)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
            }

            Divider().padding(.vertical, 4)

            if isNamingNewGroup {
                TextField("Group name", text: $newGroupName)
                    .paletteField()
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                    .onSubmit(createGroup)
            } else {
                Button {
                    isNamingNewGroup = true
                } label: {
                    Label("New Group…", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
        .frame(width: 240)
    }

    private func createGroup() {
        guard let group = viewModel.createGroup(named: newGroupName) else { return }
        viewModel.toggleGroup(group.id, forWebsite: website.domain)
        newGroupName = ""
        isNamingNewGroup = false
    }
}
