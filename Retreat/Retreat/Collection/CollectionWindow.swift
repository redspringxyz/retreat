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
            // Setup incomplete never reaches this view: the main window shows
            // the setup flow as its whole content in that state (ADR 0014).
            storageWarnings
            Divider().paletteLine()

            // An `HSplitView`, deliberately not a `NavigationSplitView`. The
            // split view is a whole toolbar apparatus — a window toolbar, a
            // sidebar-tracking separator, the title seated over the detail
            // column — and this window wants none of it: the sidebar is always
            // there (no toggle), and the title belongs centered over the
            // *window*, which is exactly what a titled window with no toolbar
            // does natively. What the split view actually contributed — two
            // panes and a draggable divider — is what `HSplitView` is.
            HSplitView {
                GroupSidebar(viewModel: viewModel)
                    .frame(minWidth: 190, idealWidth: 224, maxWidth: 300)
                VStack(spacing: 0) {
                    addWebsiteBar
                    Divider().paletteHairline()
                    WebsiteListView(viewModel: viewModel)
                    Divider().paletteLine()
                    footer
                }
                // The window's floor minus the sidebar's ceiling, so the
                // divider cannot be dragged into squashing the list below
                // what ``minimumWidth`` promised it.
                .frame(minWidth: Self.minimumWidth - 300, maxWidth: .infinity)
            }
        }
        .frame(minWidth: Self.minimumWidth, minHeight: Self.minimumHeight)
        // `quittableSheet` rather than `.sheet` on both, for the reason given
        // in `QuittableSheet.swift`: a window-modal sheet would otherwise
        // refuse a quit — and a logout — before Retreat was asked (issue #55).
        // The `isPresented:` sheet binds through ``StagedPresentation``
        // rather than through `Binding($viewModel.…)`: the projection SwiftUI
        // builds for that force-unwraps on every read, and the view model clears
        // the optional while the sheet is still on screen (issue #72).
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
            // The field and its Add button pair tighter than the bar's items,
            // so Add reads as the field's own action rather than Filter's
            // neighbor.
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                TextField(
                    "Add a website",
                    text: $viewModel.draftWebsite,
                    prompt: Text("Enter a domain or paste a link")
                )
                .paletteField()
                .accessibilityIdentifier("collection.addWebsite")
                .onSubmit(viewModel.submitDraftWebsite)
                // The subdomain question — the only add that asks — anchors to
                // the field it came from. Staged for the reason given above
                // (issue #72).
                .popover(
                    isPresented: $viewModel.pendingAddition.isPresent(),
                    arrowEdge: .bottom
                ) {
                    if let addition = stagedAddition.binding(into: $viewModel.pendingAddition) {
                        SubdomainQuestionView(
                            addition: addition,
                            onCancel: viewModel.cancelPendingAddition,
                            onAdd: viewModel.confirmPendingAddition
                        )
                    }
                }

                // The click path beside the Return path — same submit, so the
                // subdomain question and the add note behave identically.
                Button("Add", action: viewModel.submitDraftWebsite)
                    .buttonStyle(.palette)
                    .disabled(
                        viewModel.draftWebsite.trimmingCharacters(in: .whitespaces).isEmpty
                    )
                }

                TextField("Filter websites", text: $viewModel.filterText)
                    .paletteField()
                    .frame(width: 150)
                    .accessibilityLabel("Filter websites")
            }

            if let error = viewModel.addWebsiteError {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 10, trailing: 16))
    }

    // MARK: - Footer

    /// One status, one place: a dot and a word beside the one primary action
    /// (ux-overhaul wireframes, main window). While a Commitment runs the
    /// window's header carries the status, and this line quietly notes that
    /// edits land on future Commitments.
    private var footer: some View {
        HStack(spacing: 12) {
            Text(viewModel.collectionSummary)
                .foregroundStyle(.secondary)
            if viewModel.isSaving {
                ProgressView().controlSize(.mini).accessibilityLabel("Saving changes")
            }
            Spacer()
            if let hint = viewModel.collectionEditHint {
                Text(hint)
                    .foregroundStyle(.secondary)
            } else if viewModel.offersStartEntryPoint {
                if let reason = viewModel.startCommitmentUnavailableReason {
                    Text(reason)
                        .foregroundStyle(.secondary)
                } else {
                    // The dot and its word are one mark — status is color +
                    // word together, so they sit tighter than the bar's items.
                    HStack(spacing: 6) {
                        StatusDot(tone: .ready)
                        Text(EnforcementRibbon.describing(.idle).label)
                            .fontWeight(.medium)
                    }
                }
                Button(viewModel.startCommitmentTitle, action: onStartCommitment)
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.startCommitmentUnavailableReason != nil)
            }
            // No start entry point at all before setup passes — not a disabled
            // one (ADR 0014) — though in that state the setup flow is the
            // window and this footer never renders.
        }
        .font(.callout)
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
        // The status bar is chrome, like the titlebar — one tone for the
        // window's framing surfaces (screens.html, main window).
        .background(Palette.chrome)
    }

    @ViewBuilder
    private var storageWarnings: some View {
        let warnings = viewModel.storageWarnings
        if !warnings.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.footnote)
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
            .font(.callout)
            .foregroundStyle(DegradedStyle.tint)
            .padding(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .background(Palette.ochreWash)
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
