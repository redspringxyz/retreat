import RetreatCore
import RetreatStorage
import SwiftUI

/// The one Website list under the sidebar's chosen scope.
struct WebsiteListView: View {
    @Bindable var viewModel: CollectionViewModel

    var body: some View {
        ScrollViewReader { proxy in
            List(selection: $viewModel.selectedDomains) {
                ForEach(viewModel.visibleWebsites) { website in
                    WebsiteRow(viewModel: viewModel, website: website)
                        .id(website.domain)
                        .tag(website.domain)
                        // The secondary Group-assignment path drags a row onto
                        // a sidebar Group (App Map decision #5).
                        .draggable(website.domain.name)
                        .contextMenu {
                            Button("Remove Website…") {
                                viewModel.requestWebsiteDeletion(website.domain)
                            }
                        }
                }
            }
            .alternatingRowBackgrounds()
            .onChange(of: viewModel.highlightedDomain) { _, domain in
                guard let domain else { return }
                withAnimation { proxy.scrollTo(domain, anchor: .center) }
            }
            // The flash points the row out; the selection is what persists.
            .task(id: viewModel.highlightedDomain) {
                guard viewModel.highlightedDomain != nil else { return }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                withAnimation { viewModel.clearHighlight() }
            }
            .onDeleteCommand {
                // One Website at a time: the confirmation names the domain and
                // says whether it is in an active Scope.
                if viewModel.selectedDomains.count == 1,
                    let domain = viewModel.selectedDomains.first
                {
                    viewModel.requestWebsiteDeletion(domain)
                }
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
                Label("No Websites yet", systemImage: "globe")
            } description: {
                Text(
                    "Add a Website to build the collection you choose from when you start a "
                        + "Commitment. Each Website covers a domain and all of its subdomains."
                )
            }
        } else if !viewModel.filterText.isEmpty {
            ContentUnavailableView.search(text: viewModel.filterText)
        } else {
            ContentUnavailableView {
                Label("No Websites in “\(viewModel.selectedSidebarTitle)”", systemImage: "tray")
            } description: {
                Text(
                    "Drag a Website onto this Group, or use the + button on a row to add it. "
                        + "Every Website stays in All Websites either way."
                )
            }
        }
    }
}

/// One Website: its domain, what it matches, and its Group tokens.
///
/// The matching semantics are stated on the row itself — that is where the truth
/// is (ADR 0002).
private struct WebsiteRow: View {
    let viewModel: CollectionViewModel
    let website: Website

    @State private var isShowingGroupPicker = false

    private var tokens: [RetreatCore.Group] { viewModel.groupTokens(for: website) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "globe")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text(website.domain.name)
                    .font(.system(size: 13, weight: .semibold))
                HStack(spacing: 4) {
                    Text(viewModel.matching(for: website).rowDescription)
                    if tokens.isEmpty {
                        Text("·")
                        Text("ungrouped")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            ForEach(tokens) { group in
                Text(group.name)
                    .font(.system(size: 10.5))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(.quaternary, in: Capsule())
            }

            Button {
                isShowingGroupPicker = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .help("Add \(website.domain.name) to Groups")
            .accessibilityLabel("Add \(website.domain.name) to Groups")
            .popover(isPresented: $isShowingGroupPicker, arrowEdge: .bottom) {
                GroupMembershipPopover(viewModel: viewModel, website: website)
            }
        }
        .padding(.vertical, 3)
        .background {
            if viewModel.highlightedDomain == website.domain {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.accentColor.opacity(0.16))
            }
        }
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
            Text("ADD TO GROUPS")
                .font(.system(size: 10, weight: .semibold))
                .kerning(0.8)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 4)

            if viewModel.groups.isEmpty {
                Text("No Groups yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
            }

            ForEach(viewModel.groups) { group in
                Toggle(isOn: .init(
                    get: { viewModel.isWebsite(website.domain, inGroup: group.id) },
                    set: { _ in viewModel.toggleGroup(group.id, forWebsite: website.domain) }
                )) {
                    Text(group.name).font(.system(size: 12.5))
                }
                .toggleStyle(.checkbox)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
            }

            Divider().padding(.vertical, 4)

            if isNamingNewGroup {
                TextField("Group name", text: $newGroupName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                    .onSubmit(createGroup)
            } else {
                Button {
                    isNamingNewGroup = true
                } label: {
                    Label("New Group…", systemImage: "plus")
                        .font(.system(size: 12.5))
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }

            Text("Unchecking every Group leaves it ungrouped — still in All Websites.")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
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
