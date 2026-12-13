import AppKit
import RetreatCore
import RetreatIPC
import RetreatStorage
import SwiftUI
import Testing

@testable import Retreat

/// The rule the main window's `.windowResizability(.contentMinSize)` implies:
/// **no status state may give the window a minimum height it cannot be resized
/// to** (issue #81).
///
/// The window is composed of a status header that changes with the daemon's
/// status and a collection under it. AppKit works out the minimum size of a
/// `.contentMinSize` window by proposing *nothing* to the content, so anything
/// not standing behind a width floor is measured at width 0 — and text measured
/// at width 0 wraps to roughly one character a line. Before the fix, the header
/// alone answered 3327pt for Degraded with no Commitment and 2237pt for an
/// active Commitment, against a 520pt window in Idle; that number became the
/// window's minimum height, so it opened taller than the screen and refused to
/// shrink. The collection was never at fault: its own
/// ``CollectionWindow/minimumWidth`` floor kept it at 520 the whole time.
///
/// **What this suite can and cannot see.** It hosts the composed ``MainWindow``
/// — the same view the scene builds, with stub authorities and a stubbed status
/// — and asks AppKit for the minimum size the way the window manager does. That
/// is a real layout pass over the real composition. What it does not do is drive
/// the live window: whether the window on screen *reopens* at a sane size, and
/// resizes down to this minimum, is a manual case in `docs/design/ui-spec.md`
/// §17.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
struct MainWindowGeometryTests {
    /// The four status states the window has a header for (ui-spec §5): nothing
    /// running, a Commitment running, the quiet expiry beat, and ADR 0018's
    /// fail-open — Degraded with no Commitment.
    enum StatusState: String, CaseIterable {
        case idle = "Idle"
        case active = "Active"
        case expiryAcknowledgment = "expiry acknowledgment"
        case degradedWithoutCommitment = "Degraded, no Commitment"
    }

    // MARK: - The rule

    @Test("Launch reconciliation keeps the intended window visible", arguments: StatusState.allCases)
    func launchPreservesCollection(_ state: StatusState) async {
        let content = window(for: state)
        await content.setup.reconcileOnLaunch()
        #expect(!content.setup.isPresented)
        #expect(content.showsRecovery == (state == .degradedWithoutCommitment))
    }

    @Test(
        "No status state gives the window a minimum height it could not be resized to",
        arguments: StatusState.allCases
    )
    func everyStatusStateFitsOnAScreen(_ state: StatusState) {
        let minimum = minimumContentSize(of: state)

        // The window this was reported against had a 944pt display, and the
        // window was ~1900pt tall. Every state has to leave room for the menu
        // bar and the title bar on a laptop that size.
        #expect(minimum.height < 900, "\(state.rawValue) minimum height \(minimum.height)")
        #expect(minimum.width == CollectionWindow.minimumWidth)
    }

    /// The defect itself, at the level a layout pass can see it: the minimum the
    /// window manager is told must be the minimum at a width the window can
    /// actually have. Before the fix these two numbers were 3327 and 625.
    @Test(
        "The minimum a window manager is told matches the minimum at the window's own width",
        arguments: StatusState.allCases
    )
    func theMinimumIsMeasuredAtAWidthTheWindowCanHave(_ state: StatusState) {
        let unproposed = minimumContentSize(of: state).height
        let atMinimumWidth = minimumHeight(of: state, proposedWidth: CollectionWindow.minimumWidth)

        #expect(
            abs(unproposed - atMinimumWidth) < 1,
            "\(state.rawValue): \(unproposed) unproposed, \(atMinimumWidth) at the window's width"
        )
    }

    /// Issue #81 bounds the banner. The recovery buttons now occupy a separate
    /// row, and native control heights vary by macOS release.
    @Test("Degraded adds one bounded banner and one row of recovery controls")
    func degradedCostsNoMoreThanItsHeader() throws {
        let idle = minimumContentSize(of: .idle).height
        let degraded = minimumContentSize(of: .degradedWithoutCommitment).height
        let model = window(for: .degradedWithoutCommitment).active
        let presentation = try #require(model.degradedPresentation)
        let banner = NSHostingController(rootView: UnverifiedEnforcementView(presentation: presentation))
        let bannerHeight = banner.sizeThatFits(
            in: CGSize(width: CollectionWindow.minimumWidth, height: 0)
        ).height
        #expect(bannerHeight > 0)
        #expect(bannerHeight < 120)

        // The controls have 10pt of vertical padding on each side. Allow a
        // single control up to 40pt tall without hiding a second row.
        let recoveryHeight = degraded - idle - bannerHeight
        #expect(recoveryHeight > 20)
        #expect(recoveryHeight <= 60)
    }

    /// Idle is the collection and nothing else, so the floor it lands on is the
    /// collection's own — the number every other state is measured against.
    @Test("Idle's minimum is the collection's stated floor")
    func idleIsTheCollectionsFloor() {
        #expect(minimumContentSize(of: .idle).height == CollectionWindow.minimumHeight)
    }

    /// The floor is stated once, and the composed window reads the same number
    /// the collection does — the thing that broke when only the collection had
    /// one.
    @Test("The window's floor lives in one place")
    func theFloorIsStatedOnce() {
        #expect(CollectionWindow.minimumWidth == 820)
        #expect(CollectionWindow.minimumHeight == 520)
    }

    /// Every state renders a header, and each of them is bounded: the runaway
    /// was never specific to Degraded — an active Commitment measured 2237pt the
    /// same way — so all four are pinned, not just the one that was reported.
    @Test("A status header costs the window a header's worth of height, never more")
    func everyHeaderIsBounded() {
        for state in StatusState.allCases {
            let cost = minimumContentSize(of: state).height - CollectionWindow.minimumHeight
            #expect(cost >= 0, "\(state.rawValue) fell below the collection's floor")
            #expect(cost < 300, "\(state.rawValue) header cost \(cost)pt")
        }
    }

    // MARK: - Measuring

    /// The minimum content size AppKit would give a `.contentMinSize` window:
    /// the size the content answers when nothing is proposed to it.
    func minimumContentSize(of state: StatusState) -> CGSize {
        size(of: state, proposing: CGSize(width: 0, height: 0))
    }

    func minimumHeight(of state: StatusState, proposedWidth: CGFloat) -> CGFloat {
        size(of: state, proposing: CGSize(width: proposedWidth, height: 0)).height
    }

    /// Hosts the composed window and runs a real layout pass over it.
    private func size(of state: StatusState, proposing proposal: CGSize) -> CGSize {
        let content = window(for: state)
        let host = NSHostingController(rootView: content)
        let frame = CGRect(x: 0, y: 0, width: 900, height: 700)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: true
        )
        window.contentViewController = host
        host.view.frame = frame
        host.view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let size = host.sizeThatFits(in: proposal)
        #expect(!content.setup.isPresented, "Expected the collection while measuring \(state.rawValue)")
        return size
    }

    @Test func expiryReturnsToTheCollectionWithoutDemandingAnotherTest() async {
        let window = window(for: .idle)
        await window.setup.reconcileOnLaunch()
        window.active.apply(DaemonStatus(
            observedAt: .now, commitment: .expired(endedAt: .now), compatibility: DaemonCompatibility()
        ))
        #expect(!window.showsRecovery)
        window.active.acknowledgeExpiry()
        #expect(!window.showsRecovery)
        #expect(window.viewModel.startCommitmentUnavailableReason == nil)
        #expect(window.active.menuBar.items.first?.intent == .startCommitment)
    }

    @Test(arguments: [false, true])
    func returningLaunchAndReconnectDoNotProbeOrDisplayARecoveryRow(enabled: Bool) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "Retreat.didPassSetup")
        let store = SampleCollection.populatedStore()
        let status = DaemonStatus(
            observedAt: .now, commitment: .idle,
            readiness: EnforcementReadinessReport(filterConfigurationIsEnabled: enabled),
            compatibility: DaemonCompatibility()
        )
        let authority = StubCommitmentAuthorityClient(currentStatus: status)
        let active = ActiveCommitmentModel(authority: authority, collection: store)
        let session = DaemonSession(authority: authority, adopt: { active.apply($0) })
        let consent = DaemonFilterConsentSource(authority: authority, session: session, adopt: { active.apply($0) })
        let checker = DaemonEnforcementReadinessChecker(authority: authority, adopt: { active.apply($0) })
        let background = StubBackgroundItemApproval(approval: .approved)
        let setup = OnboardingModel(
            systemExtension: StubSystemExtensionApproval(approval: .approved), backgroundItem: background,
            filterConsent: consent, enforcementTest: checker, enforcement: active,
            currentStatus: { active.isDisconnected ? nil : active.daemonStatus }, completion: defaults
        )
        let window = MainWindow(
            viewModel: CollectionViewModel(store: store, enforcement: active),
            active: active, authority: authority, readinessChecker: checker, router: MenuBarRouter(), setup: setup
        )

        #expect(active.status == .connecting)
        #expect(window.viewModel.offersStartEntryPoint)
        #expect(!window.showsRecovery)
        await setup.reconcileOnLaunch()
        #expect(!setup.isPresented)
        #expect(!setup.hasProvenEnforcement)
        #expect(!window.showsRecovery)
        #expect(window.viewModel.startCommitmentUnavailableReason == nil)
        #expect(active.menuBar.items.first?.intent == .startCommitment)
        #expect(MenuBarRouting.destination(of: .startCommitment, in: active.status) == .activationFlow)

        active.markDisconnected()
        #expect(active.status == .needsAttention(.disconnected))
        #expect(window.showsRecovery)
        #expect(!active.status.canStartCommitment)
        active.apply(status)
        #expect(!window.showsRecovery)
        #expect(active.status == .idle)
        active.apply(DaemonStatus(observedAt: .now, commitment: .idle))
        #expect(active.status == .needsAttention(.incompatibleDaemon))
        #expect(window.showsRecovery)
        active.apply(status)
        background.approval = .waiting
        await setup.reconcileOnLaunch()
        #expect(active.status == .needsAttention(.approvals))
        #expect(window.showsRecovery)
        #expect(!setup.isPresented)
        #expect(!active.menuBar.items.contains { $0.intent == .startCommitment })
        #expect(authority.validationRequests == 0)
        #expect(authority.armingRequests == 0)

        if enabled {
            background.approval = .approved
            authority.validationSequence = [.failed(.networkUnavailable)]
            await setup.checkAgain()
            #expect(authority.validationRequests == 1)
            #expect(setup.idleObstacle == .networkUnavailable)
            #expect(!window.showsRecovery)
            #expect(active.status == .idle)
        }
    }

    // MARK: - The window, in a state

    /// The composed window, built the way the scene builds it: one
    /// ``ActiveCommitmentModel`` feeding both the header and the collection, so
    /// the two halves cannot be in different states.
    private func window(for state: StatusState) -> MainWindow {
        let store = SampleCollection.populatedStore()
        let active = model(for: state, store: store)
        // SwiftUI can run MainWindow's launch task during the layout pass.
        // A first-run preview fixture would replace every header with Welcome.
        let setup = OnboardingModel(
            systemExtension: StubSystemExtensionApproval(approval: .approved),
            backgroundItem: StubBackgroundItemApproval(approval: .approved),
            filterConsent: StubFilterConsent(state: .granted),
            enforcementTest: StubEnforcementTest(outcome: .passed),
            enforcement: active,
            currentStatus: { active.daemonStatus }
        )
        return MainWindow(
            viewModel: CollectionViewModel(store: store, enforcement: active),
            active: active,
            authority: StubCommitmentAuthorityClient(),
            readinessChecker: StubEnforcementReadinessChecker(),
            router: MenuBarRouter(),
            setup: setup
        )
    }

    private func model(for state: StatusState, store: CollectionStore) -> ActiveCommitmentModel {
        switch state {
        case .active:
            return SampleCollection.activeModel(store: store)
        case .expiryAcknowledgment:
            return SampleCollection.expiredModel()
        case .idle:
            return seeded(
                DaemonStatus(
                    observedAt: .now,
                    commitment: .idle,
                    enforcement: .healthy,
                    readiness: SampleCollection.validatedReadiness(),
                    compatibility: DaemonCompatibility()
                ),
                store: store
            )
        case .degradedWithoutCommitment:
            // The state the walkthrough Mac reached: a daemon reporting
            // `degraded(pathUnverified)` with nothing running (ADR 0018).
            return seeded(
                DaemonStatus(
                    observedAt: .now,
                    commitment: .idle,
                    enforcement: .degraded(.pathUnverified),
                    readiness: SampleCollection.validatedReadiness(),
                    compatibility: DaemonCompatibility()
                ),
                store: store
            )
        }
    }

    private func seeded(_ status: DaemonStatus, store: CollectionStore) -> ActiveCommitmentModel {
        let model = ActiveCommitmentModel(
            authority: StubCommitmentAuthorityClient(),
            collection: store
        )
        model.apply(status)
        return model
    }
}

/// The states are only worth measuring if the window really renders the header
/// each of them names — otherwise every case above passes by showing nothing.
@MainActor
struct MainWindowStatusHeaderTests {
    @Test("Degraded with no Commitment renders the fail-open header")
    func degradedWithoutCommitmentRendersItsHeader() throws {
        let model = ActiveCommitmentModel(
            authority: StubCommitmentAuthorityClient(),
            collection: SampleCollection.populatedStore()
        )
        model.apply(SampleCollection.unverifiedStatus(reason: .pathUnverified))

        #expect(!model.isActive)
        #expect(model.isDegraded)
        let presentation = try #require(model.degradedPresentation)
        #expect(!presentation.headline.isEmpty)
    }
}
