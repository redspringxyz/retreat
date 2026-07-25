import SwiftUI

/// The press-and-hold that begins a Commitment (App Map decision #1).
///
/// Deliberately **not** a `Button`. A button is activated by a click, by
/// Return, and by Space, and an irreversible action must not be reachable by
/// any of those. This is a plain shape carrying a continuous drag gesture, so
/// the only thing that completes it is a finger or a mouse button held down for
/// ``HoldToConfirm/requiredDuration``.
///
/// Timing comes from ``HoldToConfirm`` rather than from the animation, so the
/// rule is the one the tests state; the fill is only its picture.
struct HoldToBeginControl: View {
    let title: String
    let instruction: String
    var isEnabled = true
    let onComplete: () -> Void

    @State private var hold = HoldToConfirm()
    @State private var progress: Double = 0
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 8) {
            control
            Text(instruction)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .onDisappear(perform: cancelHold)
    }

    private var control: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.accentColor.opacity(0.10))

            // The fill is the progress; it drains back when the hold is let go.
            GeometryReader { geometry in
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.accentColor.opacity(0.32))
                    .frame(width: geometry.size.width * progress)
            }

            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.accentColor, lineWidth: 1.5)

            Label(title, systemImage: hold.isHolding ? "circle.dotted" : "circle")
                .font(.system(size: 15, weight: .semibold))
                .labelStyle(.titleAndIcon)
        }
        .frame(height: 54)
        .opacity(isEnabled ? 1 : 0.45)
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in beginHold() }
                .onEnded { _ in cancelHold() },
            isEnabled: isEnabled
        )
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityHint(ActivationCopy.holdAccessibilityHint)
        .accessibilityValue(Text("\(Int(progress * 100)) percent"))
    }

    /// Ticks the fill from ``HoldToConfirm`` itself rather than from an
    /// animation on a matching timer, so what the user watches and what decides
    /// the outcome are the same measurement.
    private func beginHold() {
        guard isEnabled, !hold.isHolding else { return }
        hold.begin(at: .now)

        holdTask = Task {
            while !Task.isCancelled, hold.isHolding {
                let instant = Date.now
                progress = hold.progress(asOf: instant)
                if hold.isSatisfied(asOf: instant) {
                    hold.release()
                    progress = 0
                    onComplete()
                    return
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    /// Releasing cancels — the progress is discarded, never banked.
    private func cancelHold() {
        holdTask?.cancel()
        holdTask = nil
        guard hold.isHolding else { return }
        hold.release()
        withAnimation(.easeOut(duration: 0.2)) { progress = 0 }
    }
}

#if DEBUG

#Preview("Hold to begin") {
    HoldToBeginControl(
        title: ActivationCopy.holdTitle,
        instruction: ActivationCopy.holdInstruction
    ) {}
    .padding(30)
    .frame(width: 420)
}

#Preview("Hold to begin — not available") {
    HoldToBeginControl(
        title: ActivationCopy.holdTitle,
        instruction: ActivationCopy.holdInstruction,
        isEnabled: false
    ) {}
    .padding(30)
    .frame(width: 420)
}

#endif
