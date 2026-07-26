import SwiftUI

/// Step 1 — what a Commitment is, that it only goes one way, and where
/// Retreat's resistance ends (ui-spec §6.1, ADR 0001, story 63).
///
/// The boundary is on the *first* screen rather than in a footnote or an About
/// box. Someone deciding whether to hand a tool this much power over their Mac
/// is owed the limits before they start, not after they discover one.
struct OnboardingWelcomeView: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        OnboardingStepLayout {
            VStack(alignment: .leading, spacing: 22) {
                OnboardingHeader(
                    title: OnboardingCopy.welcomeTitle,
                    subtitle: OnboardingCopy.welcomeSubtitle
                )

                VStack(alignment: .leading, spacing: 16) {
                    point(
                        systemImage: "calendar.badge.clock",
                        heading: OnboardingCopy.commitmentHeading,
                        body: OnboardingCopy.commitmentBody
                    )
                    point(
                        systemImage: "arrow.forward.circle",
                        heading: OnboardingCopy.oneWayHeading,
                        body: OnboardingCopy.oneWayBody
                    )
                    point(
                        systemImage: "shield.lefthalf.filled",
                        heading: OnboardingCopy.boundaryHeading,
                        body: OnboardingCopy.boundaryBody
                    )
                }

                OnboardingNote {
                    Text(OnboardingCopy.welcomeNext)
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } footer: {
            HStack {
                Spacer(minLength: 8)
                Button(OnboardingCopy.continueTitle, action: model.continueFromWelcome)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func point(systemImage: String, heading: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(heading)
                    .font(.system(size: 13.5, weight: .semibold))
                Text(body)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
