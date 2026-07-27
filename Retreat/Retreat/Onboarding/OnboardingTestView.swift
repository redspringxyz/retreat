import SwiftUI

/// Step 3 — ADR 0014's end-to-end enforcement test: running, ready, and
/// didn't-pass (ux-overhaul wireframes, Setup step 3).
///
/// The gate the whole product hangs off. Note what is not on any of these
/// states: no Skip, no Continue anyway, no "I'll do this after". The pass and
/// the completion moment are one screen — the test's success *is* setup being
/// done — and the only controls on a didn't-pass run the check again or go
/// back to the approvals.
struct OnboardingTestView: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        switch model.test {
        case .notRun, .running:
            // Nothing to pin: the running state has no action, and a divider
            // above an empty bar would imply one.
            OnboardingStepLayout { running }
        case .passed:
            OnboardingStepLayout { ready } footer: { readyFooter }
        case .didNotPass(let obstacle):
            OnboardingStepLayout { didNotPass(obstacle) } footer: { didNotPassFooter }
        }
    }

    // MARK: - Running

    private var running: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .padding(.top, 14)

            VStack(spacing: 6) {
                Text(OnboardingCopy.testTitle)
                    .font(.title3.bold())
                Text(OnboardingCopy.testBody)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 10)
    }

    // MARK: - Ready

    /// The pass and "done" merged: the test's success is the completion moment.
    private var ready: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                // The filled green check — the same mark that answers
                // "approved" everywhere else (screens.html, Setup ready).
                Image(systemName: "checkmark.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.white, Palette.active)
                    .padding(.top, 8)
                    .accessibilityHidden(true)

                Text(OnboardingCopy.readyTitle)
                    .font(.title3.bold())
                Text(OnboardingCopy.readyBody)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)

            if model.offersLaunchAtLogin {
                openAtLogin
            }
        }
    }

    /// Off by default, and framed as what it is: a visibility choice that
    /// cannot touch enforcement (story 66).
    private var openAtLogin: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(OnboardingCopy.openAtLogin, isOn: $model.launchesAtLogin)
                .toggleStyle(.checkbox)
            Text(OnboardingCopy.openAtLoginNote)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.leading, 20)
                .fixedSize(horizontal: false, vertical: true)

            if let problem = model.launchAtLoginProblem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(DegradedStyle.tint)
                    .padding(.leading, 20)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
        .background(Palette.noteWash, in: RoundedRectangle(cornerRadius: 9))
    }

    private var readyFooter: some View {
        HStack {
            Spacer(minLength: 8)
            Button(OnboardingCopy.readyDone, action: model.finish)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Didn't pass

    /// One plain sentence and Try Again; the diagnostic detail waits behind a
    /// disclosure rather than standing as a console printout.
    private func didNotPass(_ obstacle: EnforcementTestObstacle) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(.largeTitle, weight: .light))
                    .foregroundStyle(DegradedStyle.tint)
                    .padding(.top, 8)
                    .accessibilityHidden(true)

                Text(OnboardingCopy.testDidNotPassTitle)
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)

            DisclosureGroup(OnboardingCopy.detailsHandle) {
                VStack(alignment: .leading, spacing: 8) {
                    // Evidence-backed, and never invented: every case of
                    // ``EnforcementTestObstacle`` maps to something ticket 0007
                    // actually observed.
                    Text(OnboardingCopy.cause(obstacle))
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)

                    fixSteps(for: obstacle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            }
        }
    }

    /// The numbered fix, for the one obstacle whose remedy is a sequence
    /// (issue #79). Present only when there is one: a heading over an empty
    /// list would promise a fix Retreat does not have.
    @ViewBuilder
    private func fixSteps(for obstacle: EnforcementTestObstacle) -> some View {
        let steps = OnboardingCopy.steps(for: obstacle)
        if !steps.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(OnboardingCopy.fixStepsHeading)
                    .font(.callout.weight(.semibold))
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(index + 1).")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Text(step)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.top, 2)
        }
    }

    private var didNotPassFooter: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 8)
            if model.offersApprovalReview {
                Button(OnboardingCopy.reviewApprovals, action: model.reviewApprovals)
            }
            Button(OnboardingCopy.runTestAgain) {
                Task { await model.runEnforcementTest() }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }
}
