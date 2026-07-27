import SwiftUI

/// Step 3 — ADR 0014's end-to-end enforcement test: running, passed, and
/// didn't-pass (ui-spec §6 step 3, Hard States wireframe B1–B3).
///
/// The gate the whole product hangs off. Note what is not on any of these
/// states: no Skip, no Continue anyway, no "I'll do this later". The only
/// forward control appears on a pass, and the only controls on a didn't-pass
/// run the check again or go back to the approvals.
struct OnboardingTestView: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        switch model.test {
        case .notRun, .running:
            // Nothing to pin: the running state has no action, and a divider
            // above an empty bar would imply one.
            OnboardingStepLayout { running }
        case .passed:
            OnboardingStepLayout { passed } footer: { passedFooter }
        case .didNotPass(let obstacle):
            OnboardingStepLayout { didNotPass(obstacle) } footer: { didNotPassFooter }
        }
    }

    // MARK: - Running

    private var running: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
                .padding(.top, 18)

            VStack(spacing: 8) {
                Text(OnboardingCopy.testTitle)
                    .font(.system(size: 19, weight: .bold))
                Text(OnboardingCopy.testBody)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                logLine(OnboardingCopy.testLogFilterEngaged, systemImage: "checkmark", isDone: true)
                logLine(OnboardingCopy.testLogProbing, systemImage: "circle.dotted", isDone: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 9))

            networkNote
        }
        .frame(maxWidth: .infinity)
    }

    private func logLine(_ text: String, systemImage: String, isDone: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(isDone ? Color.green : Color.accentColor)
                .frame(width: 14)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Passed

    private var passed: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Color.green)
                .padding(.top, 18)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text(OnboardingCopy.testPassedTitle)
                    .font(.system(size: 19, weight: .bold))
                Text(OnboardingCopy.testPassedBody)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            networkNote
        }
        .frame(maxWidth: .infinity)
    }

    private var passedFooter: some View {
        HStack {
            Spacer(minLength: 8)
            Button(OnboardingCopy.continueTitle, action: model.continueFromTest)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canContinueFromTest)
        }
    }

    // MARK: - Didn't pass

    private func didNotPass(_ obstacle: EnforcementTestObstacle) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(DegradedStyle.tint)
                .padding(.top, 12)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text(OnboardingCopy.testDidNotPassTitle)
                    .font(.system(size: 19, weight: .bold))
                Text(OnboardingCopy.testDidNotPassBody)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Evidence-backed, and never invented: every case of
            // ``EnforcementTestObstacle`` maps to something ticket 0007
            // actually observed.
            VStack(alignment: .leading, spacing: 6) {
                Text(OnboardingCopy.likelyCauseHeading)
                    .font(.system(size: 10, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(.tertiary)
                Text(OnboardingCopy.cause(obstacle))
                    .font(.system(size: 12.5))
                    .fixedSize(horizontal: false, vertical: true)

                // The numbered fix, in the same shape the approval recovery
                // panels use, for the one obstacle whose remedy is a sequence
                // (issue #79). Present only when there is one: a heading over
                // an empty list would promise a fix Retreat does not have.
                fixSteps(for: obstacle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 13, leading: 15, bottom: 13, trailing: 15))
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 9))

            if obstacle == .networkUnavailable {
                networkNote
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func fixSteps(for obstacle: EnforcementTestObstacle) -> some View {
        let steps = OnboardingCopy.steps(for: obstacle)
        if !steps.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text(OnboardingCopy.fixStepsHeading)
                    .font(.system(size: 12.5, weight: .semibold))
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1).")
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                        Text(step)
                            .font(.system(size: 12.5))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.top, 4)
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

    /// The amended ADR 0017 in one paragraph: this step needs the network, and
    /// so does starting a Commitment, because the same check runs first every
    /// time. Said on every state of this step rather than only on the offline
    /// failure, so it reads as how Retreat works rather than as an excuse.
    private var networkNote: some View {
        OnboardingNote(systemImage: "wifi") {
            Text(OnboardingCopy.testNeedsNetwork)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
