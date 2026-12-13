import RetreatCore
import RetreatIPC
import RetreatStorage
import SwiftUI

/// The main window and the flows that open off it.
///
/// ``CollectionWindow`` stays a presentation surface with a
/// ``CollectionWindow/onStartCommitment`` seam; this view is what that seam
/// leads to. Keeping the composition here means the same activation and
/// strengthen flows can later be opened from the menu bar (ticket 0013) without
/// the collection UI knowing anything about it.
///
/// The one rule this view exists to make structural: **while a Commitment is
/// running, the Start entry point opens strengthening** (ADR 0006, story 30).
/// There is no branch here that could produce a second Commitment, and none
/// that could stop or shorten the one running.
struct MainWindow: View {
    @Bindable var viewModel: CollectionViewModel

    /// The window's one source of truth about the running Commitment. Every
    /// status in it comes from ``DaemonSession``, which is the app's only
    /// subscriber to the daemon's stream.
    @Bindable var active: ActiveCommitmentModel

    /// The XPC-backed Commitment authority in the shipping app; a stub in
    /// previews and tests. Ticket 0007's real end-to-end validation sits behind
    /// the readiness checker.
    let authority: any CommitmentAuthorityClient
    let readinessChecker: any EnforcementReadinessChecking

    /// What the menu bar has asked for. The window is where those requests are
    /// carried out, because this is where the flows live (ticket 0013).
    let router: MenuBarRouter

    let setup: OnboardingModel
    @State private var activation: ActivationFlowModel?

    var body: some View {
        content
        // The window's width floor, stated where the *whole* window is composed
        // rather than only around the collection — the fix for issue #81.
        //
        // The scene declares `.windowResizability(.contentMinSize)`, so AppKit
        // asks this content how small it can be by proposing nothing at all. A
        // zero-width proposal reaches every child that is not behind a width
        // floor, and the status header is text: at width 0 its wrapping lines
        // (`fixedSize(horizontal: false, vertical: true)`) break to roughly one
        // character each, and the header's *minimum* height came back in the
        // thousands of points — 3327 for Degraded with no Commitment, 2237 for
        // an active Commitment, against 520 for Idle. That number became the
        // window's minimum height, which is both why it opened taller than the
        // screen and why it would not shrink.
        //
        // `CollectionWindow` already carried this floor, which is why the
        // collection measured a sane 520 throughout and only the header ran
        // away. Stating it here puts the header behind the same clamp, so every
        // status state is measured at a width the window can actually have.
        // Measured after: Idle 520, expiry 568, Degraded 625, Active 767.
        .frame(minWidth: CollectionWindow.minimumWidth)
        // The branded-native surfaces (screens.html): warm ivory content
        // behind everything. The palette does the branding — the controls
        // stay standard.
        .containerBackground(Palette.content, for: .window)
        // The standard titlebar, nothing else. There is no window toolbar —
        // `CollectionWindow` composes an `HSplitView` rather than a
        // `NavigationSplitView` for exactly this — so the plain titled window
        // centers its title over the whole window natively. The alternatives
        // were tried and lost: `.toolbar(.hidden, for: .windowToolbar)` takes
        // the traffic lights with it, and a custom strip drawn into a hidden
        // titlebar's safe area is composited under the titlebar band — laid
        // out, reported by accessibility, and never visible.
        //
        // The window says what it is: the setup flow is the window's content
        // on a Mac that isn't set up (ux-overhaul wireframes), and the title
        // follows.
        .navigationTitle(windowTitle)
        .task { await setup.reconcileOnLaunch() }
        .onChange(of: active.daemonStatus?.readiness) {
            setup.reconcileReadiness()
        }
        .onChange(of: active.status) {
            if active.isActive || active.isShowingExpiryAcknowledgment {
                if setup.isPresented { setup.close() }
                if activation?.isActivating == false { activation = nil }
            }
        }
        // A request made before this window existed is followed as it appears.
        .task { follow() }
        .onChange(of: router.pending) { follow() }
        // Every one of these is a `quittableSheet`, not a `.sheet`: a
        // window-modal sheet vetoes `terminate:` before Retreat's own quit
        // policy is asked, which made ⌘Q do nothing and would have cancelled a
        // logout (issue #55, `QuittableSheet.swift`).
        .quittableSheet(item: $activation) { model in
            ActivationFlowView(model: model)
        }
        .quittableSheet(item: $active.sheet) { sheet in
            StrengthenSheet(model: active, sheet: sheet)
        }
        // The end of a Commitment is its own moment, over the window rather
        // than a band inside it (ux-overhaul wireframes). Dismissing the
        // sheet — Done or Esc — is the acknowledgment.
        .quittableSheet(isPresented: Binding(
            get: { active.isShowingExpiryAcknowledgment },
            set: { isPresented in
                if !isPresented { active.acknowledgeExpiry() }
            }
        )) {
            ExpiredCommitmentView(model: active)
        }
    }

    /// What the window is, in one word: the setup flow is the window's content
    /// on a Mac that isn't set up (ux-overhaul wireframes), and the title
    /// follows.
    private var windowTitle: String {
        setup.isPresented ? OnboardingCopy.windowTitle : "Retreat"
    }

    @ViewBuilder
    private var content: some View {
        if setup.isPresented {
            // Setup is the main screen on a Mac that isn't set up — not a
            // sheet over a window with nothing usable behind it (ux-overhaul
            // wireframes, Setup). It stays until the flow's Done, so the
            // ready moment isn't yanked away the instant the daemon reports.
            OnboardingView(model: setup)
        } else {
            VStack(spacing: 0) {
                statusHeader

                CollectionWindow(
                    viewModel: viewModel,
                    onStartCommitment: startOrStrengthen
                )
            }
        }
    }

    @ViewBuilder
    private var statusHeader: some View {
        if active.isActive {
            ActiveCommitmentView(model: active)
        }
        if active.isDisconnected && !active.isActive {
            Text("Background protection isn’t responding. Retreat shows the last known status while it reconnects.")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background { DegradedSurface() }
        } else if !active.isActive, let degraded = active.degradedPresentation {
            UnverifiedEnforcementView(presentation: degraded)
        }
        if showsRecovery {
            HStack(spacing: 12) {
                if let status = active.daemonStatus, status.compatibility?.isCompatibleWithClient != true {
                    Text(OnboardingCopy.cause(.incompatibleDaemon))
                } else if let obstacle = setup.idleObstacle {
                    Text(OnboardingCopy.cause(obstacle))
                } else if !setup.hasInspected {
                    Text("Checking setup…")
                } else if needsSetup && !setup.approvals.allAreApproved {
                    Text(SetupGateCopy.title)
                } else {
                    Text(setup.lastTestDescription)
                }
                Spacer(minLength: 4)
                DiagnosticsButton(model: setup)
                Button("Review Setup", action: setup.show)
                    .disabled(setup.isChecking)
                Button(setup.isChecking ? "Checking…" : "Check Again") {
                    Task { await setup.checkAgain() }
                }
                .disabled(setup.isChecking)
            }
            .font(.callout)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Palette.noteWash)
        }
    }

    var showsRecovery: Bool {
        !active.isActive && !active.isShowingExpiryAcknowledgment
            && (active.status != .idle || needsSetup || setup.idleObstacle != nil)
    }

    private var needsSetup: Bool {
        setup.hasInspected && (!setup.approvals.allAreApproved || active.status == .setupIncomplete
            || active.daemonStatus?.compatibility?.isCompatibleWithClient != true)
    }

    /// Carries out whatever the menu bar asked for, if anything.
    ///
    /// The destination is decided by ``MenuBarRouting`` against the status *as
    /// it is now*, not as it was when the menu was drawn — so a start clicked a
    /// heartbeat before a Commitment began opens strengthening (ADR 0006).
    /// Settings never arrives here: SwiftUI's `SettingsLink` opens that scene
    /// itself.
    private func follow() {
        guard let intent = router.consume() else { return }
        switch MenuBarRouting.destination(of: intent, in: active.status) {
        case .mainWindow, .settings, .quit:
            break
        case .onboarding:
            // The window in the setup-incomplete state *is* the setup flow;
            // opening it is all there is to do.
            setup.show()
        case .activationFlow:
            startOrStrengthen()
        case .strengthen(let verb):
            active.present(verb)
        }
    }

    /// The single start entry point.
    ///
    /// While a Commitment is running this opens strengthening and nothing else
    /// — there is no path here that appears to create a second Commitment
    /// (ADR 0006, ui-spec §8).
    private func startOrStrengthen() {
        if active.isActive {
            active.presentStrengthen()
            return
        }
        guard viewModel.status.canStartCommitment, !setup.isChecking else { return }
        guard !needsSetup else { setup.show(); return }

        activation = ActivationFlowModel(
            websites: viewModel.collectionSnapshot,
            groups: viewModel.groups,
            authority: authority,
            readinessChecker: readinessChecker,
            currentStatus: { active.isDisconnected ? nil : active.daemonStatus },
            onFinish: finish
        )
    }

    private func finish(_ outcome: ActivationFlowModel.Outcome) {
        activation = nil
        switch outcome {
        case .activated(let status):
            // The daemon is the authority on what just started; adopting its
            // reply is how the status card appears without the window forming a
            // second opinion about the Commitment.
            active.apply(status)
        case .alreadyActive:
            // A Commitment was already running, so this was a strengthen all
            // along (story 30). The refusal carries the Commitment, but asking
            // the authority for its whole answer brings enforcement health and
            // readiness with it — one round trip instead of a status this
            // window assembled itself.
            Task {
                await active.refresh()
                active.presentStrengthen()
            }
        case .cancelled:
            break
        }
    }
}
