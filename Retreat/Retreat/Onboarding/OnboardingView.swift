import SwiftUI
import RetreatIPC

/// Setup, as the main screen of the application on a Mac that isn't set up
/// (ux-overhaul wireframes: the welcome is the window, not a sheet over one).
///
/// The window is a place to be on purpose, with one path forward. What it does
/// *not* have is a way past the end-to-end test — there is no "skip" control
/// here, in any state, and the model it drives has no method that would serve
/// one (ADR 0014, story 28). Someone can still put it down the ordinary ways:
/// close the window, or quit.
struct OnboardingView: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        content
            // A fixed column so the steps don't reflow as they come and go,
            // centered in whatever the window is.
            .frame(width: OnboardingSheet.width)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.content)
            .task {
                await model.begin()
                await model.watchApprovals()
            }
            // Runs on arriving at the test step, and again if the flow is sent
            // back to step 2 and returns — the identity is the step, so a
            // re-entry is a fresh run rather than a remembered verdict.
            .task(id: model.step) { await model.runEnforcementTestIfNeeded() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .welcome:
            if model.isResuming {
                ProgressView("Checking setup…")
            } else {
                OnboardingWelcomeView(model: model)
            }
        case .installAndAuthorize:
            OnboardingApprovalsView(model: model)
        case .enforcementTest:
            OnboardingTestView(model: model)
        }
    }
}

/// The setup column's one fixed dimension.
///
/// The width is stated so every step lays out against the same measure; the
/// height is the content's — a screen holds what it holds, and a fixed frame
/// tall enough for the tallest state would leave every other state rattling
/// around in it.
enum OnboardingSheet {
    static let width: CGFloat = 540
}

/// One step's layout: the content, and an optional footer bar under a divider.
struct OnboardingStepLayout<Content: View, Footer: View>: View {
    private let content: Content
    private let footer: Footer?

    init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 24, leading: 28, bottom: 22, trailing: 28))

            if let footer {
                Divider().paletteLine()
                footer
                    .padding(EdgeInsets(top: 12, leading: 28, bottom: 14, trailing: 28))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

extension OnboardingStepLayout where Footer == EmptyView {
    /// A step with no footer — the test step while it is running has no action
    /// to offer, and a bare divider above empty space would imply one.
    init(@ViewBuilder content: () -> Content) {
        self.content = content()
        self.footer = nil
    }
}

/// The quiet card the steps use for a note that is information rather than an
/// instruction — the filter-consent heads-up, the open-at-login preference.
struct OnboardingNote<Content: View>: View {
    var systemImage: String = "info.circle"
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: systemImage)
                .font(.footnote)
                .foregroundStyle(.secondary)
            content()
            Spacer(minLength: 0)
        }
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        .background(Palette.noteWash, in: RoundedRectangle(cornerRadius: 9))
    }
}

// MARK: - Previews
// Debug-only; none of this ships.
#if DEBUG

@MainActor
enum OnboardingPreviewFixtures {
    static func model(
        systemExtension: PrivilegedComponentApproval = .notRequested,
        backgroundItem: PrivilegedComponentApproval = .notRequested,
        consent: FilterConsentState = .notYetAsked,
        outcome: EnforcementTestOutcome = .passed,
        testDuration: Duration = .zero,
        status: EnforcementStatus = .setupIncomplete,
        offersLaunchAtLogin: Bool = true,
        recheckLinger: Duration = .seconds(6)
    ) -> OnboardingModel {
        let enforcement = StubEnforcementStatusSource(status: status)
        let source = StubFilterConsent(state: consent)
        return OnboardingModel(
            systemExtension: StubSystemExtensionApproval(approval: systemExtension),
            backgroundItem: StubBackgroundItemApproval(approval: backgroundItem),
            filterConsent: source,
            enforcementTest: StubEnforcementTest(outcome: outcome, duration: testDuration),
            enforcement: enforcement,
            settings: RecordedSystemSettings(),
            launchAtLogin: offersLaunchAtLogin ? StubLaunchAtLogin() : nil,
            recheckLinger: recheckLinger,
            currentStatus: { source.latest },
            refreshEnforcement: {
                source.latest = DaemonStatus(
                    observedAt: .now, commitment: .idle, readiness: SampleCollection.validatedReadiness(),
                    compatibility: DaemonCompatibility()
                )
                enforcement.status = .idle
            }
        )
    }
}

#Preview("Step 1 — Welcome") {
    OnboardingView(model: OnboardingPreviewFixtures.model())
}

#Preview("Step 2 — Checklist, both waiting") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(systemExtension: .waiting, backgroundItem: .waiting)
    )
}

#Preview("Step 2 — Checklist, one approved") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(systemExtension: .approved, backgroundItem: .waiting)
    )
}

#Preview("Step 2 — Recovery, macOS didn’t allow it") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(
            systemExtension: .needsRecovery(.notAllowed),
            backgroundItem: .waiting
        )
    )
}

#Preview("Step 2 — Recovery, not in Applications") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(
            systemExtension: .needsRecovery(.appNotInApplications),
            backgroundItem: .notRequested
        )
    )
}

#Preview("Step 2 — Recovery, with the Try-again beat") {
    @Previewable @State var model = OnboardingPreviewFixtures.model(
        systemExtension: .needsRecovery(.extensionNotFound(code: 4)),
        backgroundItem: .waiting,
        recheckLinger: .seconds(600)
    )
    OnboardingView(model: model)
        .task {
            await model.begin()
            model.tryApprovalsAgain()
        }
}

#Preview("Step 3 — Test running") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(
            systemExtension: .approved,
            backgroundItem: .approved,
            consent: .granted,
            testDuration: .seconds(600)
        )
    )
}

#Preview("Step 3 — Ready") {
    @Previewable @State var model = OnboardingPreviewFixtures.model(
        systemExtension: .approved,
        backgroundItem: .approved,
        consent: .granted
    )
    OnboardingView(model: model)
}

#Preview("Step 3 — Didn’t pass, offline") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(
            systemExtension: .approved,
            backgroundItem: .approved,
            consent: .granted,
            outcome: .didNotPass(.networkUnavailable)
        )
    )
}

#Preview("Step 3 — Didn’t pass, background item approved and not running") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(
            systemExtension: .approved,
            backgroundItem: .approved,
            consent: .granted,
            outcome: .didNotPass(.daemonApprovedButNotRunning)
        )
    )
}

#endif
