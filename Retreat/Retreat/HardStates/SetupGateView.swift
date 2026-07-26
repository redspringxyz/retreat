import SwiftUI

/// The main window's setup-incomplete state (Hard States wireframe; ADR 0014).
///
/// One explanation, one way forward, and no way around: there is no "skip", no
/// "continue anyway", and — because ``CollectionViewModel/offersStartEntryPoint``
/// is false in this state — no start entry point anywhere behind it either.
struct SetupGateView: View {
    let gate: SetupGate

    /// Opens the four-step onboarding flow (``OnboardingView``, ticket 0012).
    /// Opening it proves nothing on its own — the gate lifts when the daemon's
    /// readiness reports a passing end-to-end validation, not when the flow
    /// says so.
    var onFinishSetup: () -> Void = {}

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 18))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 4) {
                Text(gate.title)
                    .font(.system(size: 13, weight: .bold))
                Text(gate.body)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            Button(gate.actionTitle, action: onFinishSetup)
                .buttonStyle(.borderedProminent)
        }
        .padding(EdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 18))
        .background(.quaternary.opacity(0.45))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Previews
// Debug-only; none of this ships.
#if DEBUG

#Preview("Setup gate") {
    SetupGateView(gate: SetupGate.describing(.setupIncomplete)!)
        .frame(width: 780)
}

#endif
