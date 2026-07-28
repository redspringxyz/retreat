import RetreatCore
import RetreatStorage
import SwiftUI

/// The one Website list under the sidebar's chosen scope.
struct WebsiteListView: View {
    @Bindable var viewModel: CollectionViewModel

    /// The window's undo stack: reversible removals get ⌘Z, not a dialog.
    @Environment(\.undoManager) private var undoManager


    var body: some View {
        ScrollViewReader { proxy in
            List(selection: $viewModel.selectedDomains) {
                ForEach(viewModel.visibleWebsites) { website in
                    WebsiteRow(viewModel: viewModel, website: website)
                        .id(website.domain)
                        .tag(website.domain)
                        // The warm hairline between rows, never the system's
                        // gray separator (screens.html `--w-hair`).
                        .listRowSeparatorTint(Palette.hairline)
                        // Selection is the comp's quiet wash (`--w-sel`), not
                        // the system's full-accent fill: an opaque row
                        // background covers the system highlight, and the row
                        // states its own text colors because the list still
                        // flips default foregrounds to selected-white.
                        .listRowBackground(rowBackground(for: website))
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
            // The flash points the row out; the selection is what persists.
            // Long enough to read the add note riding along with it.
            .task(id: viewModel.highlightedDomain) {
                guard viewModel.highlightedDomain != nil else { return }
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                withAnimation { viewModel.clearHighlight() }
            }
            .onDeleteCommand {
                // Multi-select works: reversible removals go together, one ⌘Z
                // brings them all back; a row the running Commitment covers
                // still gets its confirmation.
                viewModel.removeSelectedWebsites(undoManager: undoManager)
            }
            .task {
                // Removed Websites leave no icon behind on disk; and a fresh
                // look at the list is a natural moment to retry favicons that
                // missed earlier (a Commitment blocks those very fetches).
                FaviconStore.shared.prune(keeping: viewModel.collectionSnapshot.map(\.domain))
                FaviconStore.shared.retryMisses()
            }
            .onChange(of: viewModel.status.activeCommitment == nil) { _, isIdle in
                // The block that failed those fetches just ended — ask again.
                if isIdle { FaviconStore.shared.retryMisses() }
            }
            .overlay {
                if viewModel.visibleWebsites.isEmpty {
                    emptyState
                }
            }
        }
    }

    /// Opaque, so the system's own selection fill never shows through:
    /// content underneath, and when the row is chosen the same forest fill
    /// the sidebar's selection wears — or the dim neutral while attention is
    /// elsewhere.
    private func rowBackground(for website: Website) -> some View {
        RowSelectionBackground(
            isSelected: viewModel.selectedDomains.contains(website.domain)
        )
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

    /// Increased while the row is selected in a focused list — the forest
    /// fill — where every ink-and-accent tint must invert to stay legible.
    @Environment(\.backgroundProminence) private var backgroundProminence

    @State private var isShowingGroupPicker = false

    private var tokens: [RetreatCore.Group] { viewModel.groupTokens(for: website) }

    var body: some View {
        HStack(spacing: 10) {
            Favicon(domain: website.domain)

            // Explicit colors, not the default foreground: the row draws its
            // own selection fill, so it states its own ink — the palette's,
            // inverted to on-accent on the forest fill, and never the
            // system's selected-white over the dim unfocused wash.
            Text(website.domain.name)
                .fontWeight(.medium)
                .foregroundStyle(
                    backgroundProminence == .increased ? Palette.onAccent : Palette.ink
                )

            // The transient add note: the saved name and what it covers, said
            // at the moment of adding and nowhere else (ADR 0002).
            if viewModel.highlightedDomain == website.domain,
                let note = viewModel.freshAdditionNote
            {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(
                        backgroundProminence == .increased
                            ? Palette.onAccent.opacity(0.85) : Palette.muted
                    )
                    .transition(.opacity)
            }

            Spacer(minLength: 8)

            ForEach(tokens) { group in
                Chip(label: group.name)
            }

            Button {
                isShowingGroupPicker = true
            } label: {
                Image(systemName: "plus")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(
                        backgroundProminence == .increased
                            ? Palette.onAccent.opacity(0.85) : Palette.muted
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
        .padding(.vertical, 4)
        .background {
            // The freshly added row's transient wash (screens.html `.wrow.fresh`).
            if viewModel.highlightedDomain == website.domain {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Palette.accent.opacity(0.08))
            }
        }
    }
}

/// The selected row's fill: the sidebar's forest when the row is emphasized
/// — selected in a focused list, in an active window — and the dim neutral
/// otherwise.
///
/// Keyed off `backgroundProminence`, the same signal that flips the row's
/// content colors, so the fill and the ink can never disagree about which
/// state they are in (a `FocusState` on the `List` reported nothing when the
/// table took first responder — verified by screenshot probe).
private struct RowSelectionBackground: View {
    let isSelected: Bool

    @Environment(\.backgroundProminence) private var backgroundProminence

    var body: some View {
        ZStack {
            Palette.content
            if isSelected {
                if backgroundProminence == .increased {
                    Palette.accent
                } else {
                    Palette.selectionDim
                }
            }
        }
    }
}

/// The row's mark on the soft accent square (screens.html `.favi`): the site's
/// own favicon once ``FaviconStore`` has it, the accent-tinted globe until
/// then — and forever, for a site that has none.
private struct Favicon: View {
    let domain: Domain

    private let store = FaviconStore.shared

    /// Increased on the forest selection fill, where the accent-on-accent
    /// square would disappear.
    @Environment(\.backgroundProminence) private var backgroundProminence

    var body: some View {
        ZStack {
            if let icon = store.image(for: domain) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            } else {
                Image(systemName: "globe")
                    .font(.footnote)
                    .foregroundStyle(
                        backgroundProminence == .increased
                            ? Palette.onAccent : Palette.accent
                    )
            }
        }
        .frame(width: 24, height: 24)
        .background(
            backgroundProminence == .increased
                ? AnyShapeStyle(.white.opacity(0.14))
                : AnyShapeStyle(Palette.accent.opacity(0.09)),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        // Rows are lazy, so only visible Websites ever fetch. The generation
        // in the key re-runs the ask after ``FaviconStore/retryMisses()``.
        .task(id: LoadKey(domain: domain, generation: store.generation)) {
            await store.prepare(domain)
        }
    }

    private struct LoadKey: Hashable {
        let domain: Domain
        let generation: Int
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
