import SwiftUI

/// Onboarding, presented as a sheet off the main window (ui-spec §6).
///
/// A sheet for the same reason the activation flow is one: it is a place to be
/// on purpose, with one path forward. What it does *not* have is a way past the
/// end-to-end test — there is no "skip" control here, in any state, and the
/// model it drives has no method that would serve one (ADR 0014, story 28).
///
/// Closing is not skipping. Someone must be able to put this down; the setup
/// gate is still there afterwards, and reopening resumes from what is true then.
struct OnboardingView: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider()

            content
                .padding(EdgeInsets(top: 26, leading: 30, bottom: 26, trailing: 30))
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 580, height: 560)
        .task { model.begin() }
        // Live detection, for as long as onboarding is on screen: the rows flip
        // because macOS granted an approval, never because someone said so.
        .task { await model.watchApprovals() }
        // Runs on arriving at the test step, and again if the flow is sent back
        // to step 2 and returns — the identity is the step, so a re-entry is a
        // fresh run rather than a remembered verdict.
        .task(id: model.step) { await model.runEnforcementTestIfNeeded() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .welcome:
            OnboardingWelcomeView(model: model)
        case .installAndAuthorize:
            OnboardingApprovalsView(model: model)
        case .enforcementTest:
            OnboardingTestView(model: model)
        case .done:
            OnboardingDoneView(model: model)
        }
    }

    private var titleBar: some View {
        ZStack {
            Text(OnboardingCopy.windowTitle(step: model.step))
                .font(.system(size: 13, weight: .semibold))
            HStack {
                Spacer()
                Button(OnboardingCopy.close, action: model.close)
                    .buttonStyle(.link)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(EdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 14))
    }
}

/// The heading pair each step opens with.
struct OnboardingHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 21, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The quiet card the steps use for a note that is information rather than an
/// instruction — the network caveat, the launch-at-login preference.
struct OnboardingNote<Content: View>: View {
    var systemImage: String = "info.circle"
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            content()
            Spacer(minLength: 0)
        }
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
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
        outcome: EnforcementTestOutcome = .passed,
        testDuration: Duration = .zero,
        status: EnforcementStatus = .setupIncomplete,
        offersLaunchAtLogin: Bool = true
    ) -> OnboardingModel {
        OnboardingModel(
            systemExtension: StubSystemExtensionApproval(approval: systemExtension),
            backgroundItem: StubBackgroundItemApproval(approval: backgroundItem),
            enforcementTest: StubEnforcementTest(outcome: outcome, duration: testDuration),
            enforcement: StubEnforcementStatusSource(status: status),
            settings: RecordedSystemSettings(),
            launchAtLogin: offersLaunchAtLogin ? StubLaunchAtLogin() : nil
        )
    }

    /// A model already standing on a step, for a preview that wants to look at
    /// one rather than walk to it.
    static func standing(
        on step: OnboardingStep,
        systemExtension: PrivilegedComponentApproval = .approved,
        backgroundItem: PrivilegedComponentApproval = .approved,
        outcome: EnforcementTestOutcome = .passed,
        testDuration: Duration = .zero
    ) async -> OnboardingModel {
        let model = model(
            systemExtension: systemExtension,
            backgroundItem: backgroundItem,
            outcome: outcome,
            testDuration: testDuration
        )
        model.begin()
        if step >= .enforcementTest { await model.runEnforcementTestIfNeeded() }
        if step == .done { model.continueFromTest() }
        return model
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

#Preview("Step 2 — Recovery, restart required") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(
            systemExtension: .needsRecovery(.restartRequired),
            backgroundItem: .approved
        )
    )
}

#Preview("Step 3 — Test running") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(
            systemExtension: .approved,
            backgroundItem: .approved,
            testDuration: .seconds(600)
        )
    )
}

#Preview("Step 3 — Test passed") {
    @Previewable @State var model = OnboardingPreviewFixtures.model(
        systemExtension: .approved,
        backgroundItem: .approved
    )
    OnboardingView(model: model)
}

#Preview("Step 3 — Didn’t pass, offline") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(
            systemExtension: .approved,
            backgroundItem: .approved,
            outcome: .didNotPass(.networkUnavailable)
        )
    )
}

#Preview("Step 3 — Didn’t pass, routed around the filter") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(
            systemExtension: .approved,
            backgroundItem: .approved,
            outcome: .didNotPass(.connectionNotDropped)
        )
    )
}

#Preview("Step 3 — Didn’t pass, extension not approved") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(
            systemExtension: .approved,
            backgroundItem: .approved,
            outcome: .didNotPass(.extensionNotApproved)
        )
    )
}

#Preview("Step 4 — Done") {
    @Previewable @State var model: OnboardingModel?
    Group {
        if let model {
            OnboardingView(model: model)
        } else {
            ProgressView()
        }
    }
    .task { model = await OnboardingPreviewFixtures.standing(on: .done) }
}

#endif
