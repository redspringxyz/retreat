import AppKit
import SwiftUI

/// Step 1 — the three facts that matter, one line each (ux-overhaul
/// wireframes, Setup step 1).
///
/// The resistance boundary is on the *first* screen as one clause — someone
/// deciding whether to hand a tool this much power over their Mac is owed the
/// limit before they start. The full statement lives in Settings ▸ About.
struct OnboardingWelcomeView: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        OnboardingStepLayout {
            VStack(alignment: .leading, spacing: 22) {
                VStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 56, height: 56)
                        .accessibilityHidden(true)

                    Text(OnboardingCopy.welcomeTitle)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 6)

                VStack(alignment: .leading, spacing: 12) {
                    fact(systemImage: "clock", OnboardingCopy.chooseFact)
                    fact(systemImage: "arrow.forward.circle", OnboardingCopy.oneWayFact)
                    fact(systemImage: "shield.lefthalf.filled", OnboardingCopy.boundaryFact)
                }
            }
        } footer: {
            HStack {
                Text(OnboardingCopy.welcomeFooter)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button(OnboardingCopy.continueTitle, action: model.continueFromWelcome)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func fact(systemImage: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
