import RetreatCore
import RetreatStorage
import SwiftUI

/// The main window in Idle: a sidebar of Groups with **All Websites** pinned on
/// top, over the one Website list (ui-spec §7, ADR 0003).
///
/// The same window serves while a Commitment is active — the collection stays
/// editable and carries a hint that edits land on future Commitments only
/// (ADR 0005). The active status card, the activation flow, and the setup gate
/// are tickets 0010, 0009, and 0011.
struct CollectionWindow: View {
    /// The narrowest the main window may be: the sidebar, the Website list and
    /// the footer's Start entry point side by side.
    ///
    /// Stated here and read by ``MainWindow``, because the scene declares
    /// `.windowResizability(.contentMinSize)` — so this number *is* the
    /// window's minimum width, and everything the window composes has to be
    /// measured at it rather than at whatever the layout system proposes while
    /// working that minimum out (issue #81).
    static let minimumWidth: CGFloat = 820

    /// The shortest this collection may be, header or no header. The window's
    /// minimum height is this plus whatever the status header above it needs.
    static let minimumHeight: CGFloat = 520

    @Bindable var viewModel: CollectionViewModel

    /// Routes to the deliberate activation flow (ticket 0009) or, while a
    /// Commitment is active, to strengthening it (ticket 0010). Never activates
    /// anything itself: there is no inline or quick activation (ADR 0004).
    var onStartCommitment: () -> Void = {}

    /// False when the window above is already showing the active-Commitment
    /// status card (ticket 0010), which carries the same truth in more detail.
    /// Two status surfaces stacked on each other would be two chances to
    /// disagree (ui-spec §2 principle 6).
    var showsEnforcementRibbon = true

    /// Opens ticket 0012's onboarding flow from the setup gate.
    var onFinishSetup: () -> Void = {}

    /// What the two editable sheets read while the view model is clearing the
    /// state behind them. Both sheets write back into their staged value, so
    /// neither can be reduced to the value snapshot `quittableSheet(item:)`
    /// hands over — and a force-unwrapping projection over state the model nils
    /// mid-update is what crashed adding a Website (issue #72). See
    /// ``StagedPresentation``.
    @State private var stagedAddition = StagedPresentation<PendingWebsiteAddition>()
    @State private var stagedGroupDeletion = StagedPresentation<PendingGroupDeletion>()

    var body: some View {
        VStack(spacing: 0) {
            if let gate = viewModel.setupGate {
                // The gate replaces the ribbon rather than sitting beside it:
                // before the end-to-end test passes there is one thing to say
                // and one thing to do (ADR 0014).
                SetupGateView(gate: gate, onFinishSetup: onFinishSetup)
            } else if showsEnforcementRibbon {
                EnforcementRibbonView(ribbon: viewModel.ribbon())
            }
            if let hint = viewModel.collectionEditHint {
                ActiveCommitmentHintView(hint: hint)
            }
            storageWarnings
            Divider()

            NavigationSplitView {
                GroupSidebar(viewModel: viewModel)
                    .navigationSplitViewColumnWidth(min: 190, ideal: 224, max: 300)
            } detail: {
                VStack(spacing: 0) {
                    addWebsiteBar
                    Divider()
                    WebsiteListView(viewModel: viewModel)
                    Divider()
                    footer
                }
            }
            .navigationSplitViewStyle(.balanced)
        }
        .frame(minWidth: Self.minimumWidth, minHeight: Self.minimumHeight)
        // `quittableSheet` rather than `.sheet` on all three, for the reason
        // given in `QuittableSheet.swift`: a window-modal sheet would otherwise
        // refuse a quit — and a logout — before Retreat was asked (issue #55).
        // The two `isPresented:` sheets bind through ``StagedPresentation``
        // rather than through `Binding($viewModel.…)`: the projection SwiftUI
        // builds for that force-unwraps on every read, and the view model clears
        // both of these optionals while the sheet is still on screen (issue #72).
        .quittableSheet(isPresented: $viewModel.pendingAddition.isPresent()) {
            if let addition = stagedAddition.binding(into: $viewModel.pendingAddition) {
                AddWebsiteSheet(
                    addition: addition,
                    onCancel: viewModel.cancelPendingAddition,
                    onAdd: viewModel.confirmPendingAddition
                )
            }
        }
        .quittableSheet(isPresented: $viewModel.pendingGroupDeletion.isPresent()) {
            if let deletion = stagedGroupDeletion.binding(into: $viewModel.pendingGroupDeletion) {
                DeleteGroupSheet(
                    deletion: deletion,
                    onCancel: viewModel.cancelGroupDeletion,
                    onDelete: viewModel.confirmGroupDeletion
                )
            }
        }
        .quittableSheet(item: $viewModel.pendingWebsiteDeletion) { deletion in
            DeleteWebsiteSheet(
                copy: deletion.copy,
                onCancel: viewModel.cancelWebsiteDeletion,
                onDelete: viewModel.confirmWebsiteDeletion
            )
        }
    }

    // MARK: - Add a Website

    private var addWebsiteBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                TextField(
                    "Add a Website…",
                    text: $viewModel.draftWebsite,
                    prompt: Text("Add a Website — a domain, URL, or www. address")
                )
                .textFieldStyle(.roundedBorder)
                .onSubmit(viewModel.submitDraftWebsite)

                Button("Add…", action: viewModel.submitDraftWebsite)
                    .disabled(viewModel.draftWebsite.trimmingCharacters(in: .whitespaces).isEmpty)

                TextField("Filter", text: $viewModel.filterText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                    .accessibilityLabel("Filter Websites")
            }

            // Matching semantics at the point of entry (ui-spec §7).
            Text("A Website covers the domain and all of its subdomains.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)

            if let error = viewModel.addWebsiteError {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let notice = viewModel.duplicateNotice {
                HStack(spacing: 6) {
                    Label(notice, systemImage: "checkmark.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Button("Dismiss", action: viewModel.dismissDuplicateNotice)
                        .buttonStyle(.link)
                        .font(.system(size: 11.5))
                }
            }
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 10, trailing: 16))
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 12) {
            Text(viewModel.collectionSummary)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
            if viewModel.offersStartEntryPoint {
                if let reason = viewModel.startCommitmentUnavailableReason {
                    Text(reason)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Button(viewModel.startCommitmentTitle, action: onStartCommitment)
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.startCommitmentUnavailableReason != nil)
            } else {
                // No start entry point at all — not a disabled one. The
                // end-to-end enforcement test has not passed, so the path does
                // not exist to be pressed (ADR 0014, ticket 0011).
                Text(viewModel.startEntryPointAbsentNote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(EdgeInsets(top: 11, leading: 16, bottom: 11, trailing: 16))
        .background(.quaternary.opacity(0.25))
    }

    @ViewBuilder
    private var storageWarnings: some View {
        let warnings = viewModel.storageWarnings
        if !warnings.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 11))
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(warnings, id: \.self) { warning in
                        Text(warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Button("Dismiss", action: viewModel.acknowledgeStorageWarnings)
                    .buttonStyle(.link)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.orange)
            .padding(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .background(Color.orange.opacity(0.10))
        }
    }
}

// MARK: - Previews
// Debug-only; none of this ships.
#if DEBUG

#Preview("Empty collection") {
    CollectionWindow(viewModel: SampleCollection.viewModel(store: SampleCollection.emptyStore()))
}

#Preview("Grouped & ungrouped Websites") {
    CollectionWindow(
        viewModel: SampleCollection.viewModel(store: SampleCollection.populatedStore())
    )
}

#Preview("Active Commitment — edit hint") {
    CollectionWindow(
        viewModel: SampleCollection.viewModel(
            store: SampleCollection.populatedStore(),
            status: .active(SampleCollection.commitment())
        )
    )
}

#Preview("Active Commitment — Degraded") {
    CollectionWindow(
        viewModel: SampleCollection.viewModel(
            store: SampleCollection.populatedStore(),
            status: .active(SampleCollection.commitment(health: .degraded))
        )
    )
}

/// The gate, and the footer where the start entry point is *not* rendered.
#Preview("Setup incomplete — the gate") {
    CollectionWindow(
        viewModel: SampleCollection.viewModel(
            store: SampleCollection.populatedStore(),
            status: .setupIncomplete
        )
    )
}

/// Fail-open with nothing running: no start entry point either (ADR 0018).
#Preview("Enforcement unverified — no Commitment running") {
    CollectionWindow(
        viewModel: SampleCollection.viewModel(
            store: SampleCollection.populatedStore(),
            status: .enforcementUnverified(.failedOpen)
        )
    )
}

#Preview("Delete Group dialog") {
    @Previewable @State var viewModel = SampleCollection.viewModel(
        store: SampleCollection.populatedStore()
    )
    CollectionWindow(viewModel: viewModel)
        .task {
            if let social = viewModel.groups.first(where: { $0.name == "Social" }) {
                viewModel.requestGroupDeletion(social.id)
            }
        }
}

#Preview("Delete Website in an active Scope") {
    @Previewable @State var viewModel = SampleCollection.viewModel(
        store: SampleCollection.populatedStore(),
        status: .active(SampleCollection.commitment())
    )
    CollectionWindow(viewModel: viewModel)
        .task {
            if let reddit = Domain("reddit.com") {
                viewModel.requestWebsiteDeletion(reddit)
            }
        }
}

#endif
