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

    /// Builds ticket 0012's onboarding flow, closing over the things it reaches
    /// that this window does not hold — the system extension activator the app
    /// already owns, the daemon registration, the launch-at-login preference.
    ///
    /// A factory rather than a model, because a flow exists while someone is in
    /// it: it is created when the gate is used and released when it closes, and
    /// the next one re-detects rather than resuming a stale object.
    let makeOnboarding: @MainActor (OnboardingDismissal) -> OnboardingModel

    @State private var activation: ActivationFlowModel?
    @State private var onboarding: OnboardingModel?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            content
        }
        // The hidden titlebar still reserves its height as a safe area; left
        // alone, the strip would start below it and the traffic lights would
        // float over a bare content-colored gap. The strip owns the top edge.
        .ignoresSafeArea(.container, edges: .top)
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
        // The window still says what it is — Mission Control, the Window menu
        // and VoiceOver read this even though the hidden titlebar draws no
        // title of its own; the visible one is ``topBar``'s.
        .navigationTitle(windowTitle)
        // Neither the ticker nor the subscription belongs to this window. Both
        // are started once by the app scene: the subscription carries this
        // process's presence (ticket 0014), and the countdown feeds a menu bar
        // that keeps running when the last window closes (ticket 0013).
        .task { await active.refresh() }
        .task { syncSetup() }
        .onChange(of: active.status) { syncSetup() }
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
        onboarding == nil ? "Retreat" : OnboardingCopy.windowTitle
    }

    /// The comp's `.tbar` heights (screens.html): full for the collection,
    /// slim for setup. Stated once, because the geometry tests measure the
    /// composed window and have to know what the strip costs.
    static let topBarHeight: CGFloat = 48
    static let slimTopBarHeight: CGFloat = 40

    /// The comp's top bar (screens.html `.tbar`): one narrow full-width chrome
    /// strip, title centered over the whole window, a line under it, and the
    /// system's traffic lights floating over its leading edge — drawn by the
    /// window, not by this strip (`.windowStyle(.hiddenTitleBar)`).
    private var topBar: some View {
        Text(windowTitle)
            .font(.system(size: 13, weight: .semibold))
            .frame(maxWidth: .infinity)
            .frame(height: onboarding == nil ? Self.topBarHeight : Self.slimTopBarHeight)
            .background(Palette.chrome)
            .overlay(alignment: .bottom) {
                Divider().paletteLine()
            }
    }

    @ViewBuilder
    private var content: some View {
        if let onboarding {
            // Setup is the main screen on a Mac that isn't set up — not a
            // sheet over a window with nothing usable behind it (ux-overhaul
            // wireframes, Setup). It stays until the flow's Done, so the
            // ready moment isn't yanked away the instant the daemon reports.
            OnboardingView(model: onboarding)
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
        } else if let degraded = active.degradedPresentation {
            // Fail-open with nothing running: Retreat is not blocking, and that
            // is too important to leave to a one-line ribbon (ADR 0018).
            UnverifiedEnforcementView(presentation: degraded)
        }
    }

    /// Puts the setup flow up whenever the daemon reports setup incomplete —
    /// first run, and any later loss of a privileged component.
    ///
    /// Opening it decides nothing. The flow runs ADR 0014's end-to-end test,
    /// the pass lands in the *daemon's* readiness report, and the next status
    /// push is what clears the gate — this window has no way to lift it by
    /// itself, and neither has the flow. The flow leaves when the user presses
    /// Done (its `onClose`), not when the status flips, so the completion
    /// moment is theirs to end.
    private func syncSetup() {
        guard active.status == .setupIncomplete, onboarding == nil else { return }
        onboarding = makeOnboarding(OnboardingDismissal { onboarding = nil })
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
            syncSetup()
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
        guard viewModel.status.canStartCommitment else { return }

        activation = ActivationFlowModel(
            websites: viewModel.collectionSnapshot,
            groups: viewModel.groups,
            authority: authority,
            readinessChecker: readinessChecker,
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
