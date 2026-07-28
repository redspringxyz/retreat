import RetreatCore
import SwiftUI

/// The sidebar of Groups, with **All Websites** pinned above them.
///
/// Groups are labels over one collection, not separate lists (ADR 0003), and
/// All Websites is a positive choice that always includes ungrouped Websites —
/// never an ambiguous empty selection (story 12).
struct GroupSidebar: View {
    @Bindable var viewModel: CollectionViewModel

    @State private var isNamingNewGroup = false
    @State private var newGroupName = ""
    @State private var renamingGroup: RetreatCore.Group.ID?
    @State private var renamedGroupName = ""

    /// Which Group the rename prompt is about, kept so the prompt's own action
    /// never has to re-read state that may already have been cleared. The
    /// prompt is `isPresented:`-shaped because `.alert` on macOS 15 offers no
    /// `item:` form that takes a text field, so the tolerance has to live in the
    /// reads instead (issue #72, ``StagedPresentation``).
    @State private var stagedRename = StagedPresentation<RetreatCore.Group.ID>()

    var body: some View {
        List(selection: $viewModel.sidebarSelection) {
            Section {
                row(
                    title: "All Websites",
                    systemImage: "square.stack.3d.up",
                    count: viewModel.websiteCount(for: .allWebsites),
                    isPinned: true
                )
                .tag(SidebarSelection.allWebsites)
            }

            Section("Groups") {
                ForEach(viewModel.groups) { group in
                    row(
                        title: group.name,
                        systemImage: "square.grid.2x2",
                        count: viewModel.websiteCount(for: .group(group.id)),
                        isPinned: false
                    )
                    .tag(SidebarSelection.group(group.id))
                    // The secondary assignment path (App Map decision #5).
                    .dropDestination(for: String.self) { names, _ in
                        viewModel.assignDroppedDomainNames(names, toGroup: group.id)
                    }
                    .contextMenu {
                        Button("Rename Group…") {
                            renamedGroupName = group.name
                            renamingGroup = group.id
                            stagedRename.staged(group.id)
                        }
                        Button("Delete Group…") {
                            viewModel.requestGroupDeletion(group.id)
                        }
                    }
                }
                if viewModel.groups.isEmpty {
                    Text("No groups yet")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .selectionDisabled()
                }
            }
        }
        .listStyle(.sidebar)
        // The tinted sidebar (screens.html, main window): an opaque warm
        // surface from the palette in place of the system material, so the
        // column reads as part of the ivory window rather than a translucency.
        .scrollContentBackground(.hidden)
        // Breathing room between the toolbar and the first row — the list
        // otherwise draws "All Websites" flush against the top bar. A safe-area
        // strip rather than `contentMargins`, which re-applied unpredictably as
        // the split view re-laid out.
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: 10)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                newGroupName = ""
                isNamingNewGroup = true
            } label: {
                Label("New Group", systemImage: "plus")
                    .font(.callout)
            }
            .buttonStyle(.accessoryBar)
            .padding(8)
        }
        .background(Palette.sidebar)
        // `quittableAlert` rather than `.alert` on both, for the reason given in
        // `QuittableAlert.swift`: a SwiftUI alert is a window-modal sheet, and it
        // would otherwise refuse a quit — and a logout — before Retreat was ever
        // asked (issue #57).
        .quittableAlert("New Group", isPresented: $isNamingNewGroup) {
            TextField("Name", text: $newGroupName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                if let group = viewModel.createGroup(named: newGroupName) {
                    viewModel.sidebarSelection = .group(group.id)
                }
            }
        }
        .quittableAlert("Rename Group", isPresented: $renamingGroup.isPresent()) {
            TextField("Name", text: $renamedGroupName)
            Button("Cancel", role: .cancel) { renamingGroup = nil }
            Button("Rename") {
                if let id = stagedRename.staged(renamingGroup) {
                    viewModel.renameGroup(id, to: renamedGroupName)
                }
                renamingGroup = nil
            }
        }
    }

    private func row(
        title: String,
        systemImage: String,
        count: Int,
        isPinned: Bool
    ) -> some View {
        HStack(spacing: 7) {
            SidebarRowIcon(systemImage: systemImage, isPinned: isPinned)
            Text(title)
                .fontWeight(isPinned ? .semibold : .regular)
                .lineLimit(1)
            Spacer(minLength: 6)
            Text("\(count)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .accessibilityLabel("\(title), \(counted(count, "website", "websites"))")
    }
}

/// The row's leading mark. The pinned All Websites icon is accent-tinted —
/// invisible on the sidebar's own accent selection fill, so it inverts to the
/// on-accent tone when the row is selected and emphasized (the sidebar keeps
/// the system's selection, unlike the website list).
private struct SidebarRowIcon: View {
    let systemImage: String
    let isPinned: Bool

    @Environment(\.backgroundProminence) private var backgroundProminence

    var body: some View {
        Image(systemName: systemImage)
            .foregroundStyle(iconStyle)
            .font(.callout)
    }

    private var iconStyle: AnyShapeStyle {
        guard isPinned else { return AnyShapeStyle(.secondary) }
        return backgroundProminence == .increased
            ? AnyShapeStyle(Palette.onAccent)
            : AnyShapeStyle(Color.accentColor)
    }
}
