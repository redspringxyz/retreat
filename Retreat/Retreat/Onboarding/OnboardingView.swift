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

            // The step lays itself out inside what is left, with a scrolling
            // body and its own pinned footer (``OnboardingStepLayout``). The
            // sheet is a fixed size, so anything taller than it has to scroll;
            // it used to be clipped instead, and a recovery panel was enough to
            // push the whole footer past the bottom edge (issue #55).
            content
        }
        .frame(width: OnboardingSheet.width, height: OnboardingSheet.height)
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

/// The sheet's size, and the rule that goes with it.
///
/// A sheet this size is a deliberate choice — onboarding is a place to be on
/// purpose, and a window that resized itself as states came and went would make
/// the highest-friction moment in the product jumpy. The rule the size implies is
/// the one issue #55 caught being broken: **no step may render a control the
/// sheet cannot show.** A fixed frame plus content taller than it means clipping
/// unless something scrolls, so ``OnboardingStepLayout`` makes every step's body
/// scroll and pins its footer where it cannot be pushed off.
enum OnboardingSheet {
    static let width: CGFloat = 580
    static let height: CGFloat = 560

    /// The inset the step content carries. Named so the layout and anything
    /// reasoning about the space left over agree.
    static let contentPadding = EdgeInsets(top: 26, leading: 30, bottom: 20, trailing: 30)

    static let footerPadding = EdgeInsets(top: 14, leading: 30, bottom: 18, trailing: 30)
}

/// One step's layout: a body that scrolls when it is taller than the sheet, and
/// an optional footer pinned below it.
///
/// Every step goes through this, not just the one that was seen to clip. The
/// approvals step overflowed because a recovery panel appeared under two rows
/// that were already there, but the welcome's three points, a did-not-pass with
/// its cause and the network note, and Done with the launch-at-login card are all
/// close enough to the sheet's height that a longer sentence or a larger
/// accessibility text size would do the same thing.
///
/// The footer is outside the scroll view rather than at the end of it, because
/// the deep link and the primary action are what someone is looking for: a
/// footer that had to be scrolled to would be a footer people miss.
struct OnboardingStepLayout<Content: View, Footer: View>: View {
    private let content: Content
    private let footer: Footer?

    init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(OnboardingSheet.contentPadding)
            }
            // No rubber-banding on a step that already fits: a sheet that
            // bounced when there was nothing to scroll would suggest something
            // is hidden when nothing is.
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let footer {
                Divider()
                footer
                    .padding(OnboardingSheet.footerPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

extension OnboardingStepLayout where Footer == EmptyView {
    /// A step with nothing pinned — the test step while it is running has no
    /// action to offer, and a bare divider above empty space would imply one.
    init(@ViewBuilder content: () -> Content) {
        self.content = content()
        self.footer = nil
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
        offersLaunchAtLogin: Bool = true,
        recheckLinger: Duration = .seconds(6)
    ) -> OnboardingModel {
        OnboardingModel(
            systemExtension: StubSystemExtensionApproval(approval: systemExtension),
            backgroundItem: StubBackgroundItemApproval(approval: backgroundItem),
            enforcementTest: StubEnforcementTest(outcome: outcome, duration: testDuration),
            enforcement: StubEnforcementStatusSource(status: status),
            settings: RecordedSystemSettings(),
            launchAtLogin: offersLaunchAtLogin ? StubLaunchAtLogin() : nil,
            recheckLinger: recheckLinger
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

/// The state issue #55 was reported from, as far as a preview can stand in for
/// it: a stuck extension whose panel names a code, with the other row still
/// moving. This is also the tallest step 2 gets — if the footer is not visible
/// here, the sheet is clipping again.
#Preview("Step 2 — Recovery, macOS couldn’t find the extension") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(
            systemExtension: .needsRecovery(.extensionNotFound(code: 4)),
            backgroundItem: .waiting
        )
    )
}

/// The beat "Try again" leaves, on the surface it has to be read against. It was
/// reported as an unreadable flash of grey (issue #59): the lifetime is fixed in
/// the model, and this is the half a person's eyes have to settle for.
#Preview("Step 2 — Recovery, with the Try-again beat") {
    @Previewable @State var model = OnboardingPreviewFixtures.model(
        systemExtension: .needsRecovery(.extensionNotFound(code: 4)),
        backgroundItem: .waiting,
        recheckLinger: .seconds(600)
    )
    OnboardingView(model: model)
        .task {
            model.begin()
            model.tryApprovalsAgain()
        }
}

#Preview("Step 2 — Recovery, no record of the background item") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(
            systemExtension: .approved,
            backgroundItem: .needsRecovery(.registrationNotFound)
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

/// Issue #79's state, and the tallest step 3 gets: the only did-not-pass that
/// carries a numbered fix under its cause. If the footer is not visible here,
/// the sheet is clipping.
#Preview("Step 3 — Didn’t pass, background item approved and not running") {
    OnboardingView(
        model: OnboardingPreviewFixtures.model(
            systemExtension: .approved,
            backgroundItem: .approved,
            outcome: .didNotPass(.daemonApprovedButNotRunning)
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
