import SwiftUI

/// Step 4 — readiness confirmed, one optional preference, and the hand-off to
/// the Idle main window (ui-spec §6 step 4, ADR 0013).
///
/// It confirms and then gets out of the way. There is no "start your first
/// Commitment" shortcut here: activation is four deliberate beats reached from
/// the main window (ADR 0004), and finishing setup is not the moment to hurry
/// someone into an irreversible decision.
struct OnboardingDoneView: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        OnboardingStepLayout {
            VStack(alignment: .leading, spacing: 20) {
                VStack(spacing: 14) {
                    Image(systemName: "checkmark.seal")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(Color.green)
                        .padding(.top, 10)
                        .accessibilityHidden(true)

                    VStack(spacing: 8) {
                        Text(OnboardingCopy.doneTitle)
                            .font(.system(size: 21, weight: .bold))
                        Text(OnboardingCopy.doneBody)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity)

                if model.offersLaunchAtLogin {
                    launchAtLogin
                }

                OnboardingNote(systemImage: "wifi") {
                    Text(OnboardingCopy.doneChecksBeforeEveryCommitment)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } footer: {
            HStack {
                Spacer(minLength: 8)
                Button(OnboardingCopy.doneFinish, action: model.finish)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// Off by default, and framed as what it is: a visibility choice that
    /// cannot touch enforcement (story 66). The note is the same sentence
    /// Settings shows beside the same switch, so the two surfaces say one thing.
    private var launchAtLogin: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(OnboardingCopy.launchAtLoginHeading)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            Toggle(OnboardingCopy.launchAtLogin, isOn: $model.launchesAtLogin)
                .font(.system(size: 13))

            Text(OnboardingCopy.launchAtLoginNote)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let problem = model.launchAtLoginProblem {
                Text(problem)
                    .font(.system(size: 11.5))
                    .foregroundStyle(DegradedStyle.tint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 9))
    }
}
