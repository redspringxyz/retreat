import RetreatCore
import SwiftUI

/// The Degraded palette (App Map decision #2).
///
/// Amber, never red. Red is the colour of something that went wrong and needs
/// fixing; Degraded is neither. The Commitment is intact, enforcement may well
/// still be working, and there is nothing for the user to fix — what is missing
/// is Retreat's evidence, and amber is the honest register for that.
enum DegradedStyle {
    /// Ochre rather than the system's alert orange, so Degraded reads as its own
    /// state and not as a warning badge.
    static let tint = Color(red: 0.72, green: 0.49, blue: 0.10)

    static let surfaceOpacity = 0.10
    static let hatchOpacity = 0.16
}

/// The diagonal hatch behind every Degraded surface.
///
/// Colour alone cannot carry a state this load-bearing: a person who does not
/// distinguish amber from green would otherwise read a Degraded Commitment as a
/// healthy one. The texture makes the state legible without colour, and it is
/// the same mark ticket 0013 fills the menu bar glyph with, so the three states
/// read the same way in both places (App Map decision #6).
struct DiagonalHatch: Shape {
    var spacing: CGFloat = 7

    /// Where each stripe crosses the top edge. Runs from off the left edge, so
    /// the stripes that slope in from outside the rect are drawn too and the
    /// texture has no bald corner.
    func stripeOffsets(in rect: CGRect) -> [CGFloat] {
        guard spacing > 0, rect.width > 0, rect.height > 0 else { return [] }
        return Array(stride(from: -rect.height, to: rect.width, by: spacing))
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for offset in stripeOffsets(in: rect) {
            path.move(to: CGPoint(x: rect.minX + offset, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX + offset + rect.height, y: rect.maxY))
        }
        return path
    }
}

/// The amber wash and hatch that replace the healthy presentation.
struct DegradedSurface: View {
    var body: some View {
        DegradedStyle.tint.opacity(DegradedStyle.surfaceOpacity)
            .overlay {
                DiagonalHatch()
                    .stroke(
                        DegradedStyle.tint.opacity(DegradedStyle.hatchOpacity),
                        lineWidth: 1
                    )
            }
            .clipped()
            // The texture is decoration; the words carry the meaning.
            .accessibilityHidden(true)
    }
}

/// What every Degraded surface says, laid out the same way wherever it appears.
///
/// There is no button on it, and that is the design. Recovery is automatic
/// through the End Time, so a control would either do nothing or offer a way
/// out of the Commitment — and Degraded is never a lever (ui-spec §11,
/// ADR 0018). The one legitimately useful thing a person might know is stated
/// as information, beside a status that says the retry loop is already running.
struct DegradedBanner: View {
    let presentation: DegradedPresentation

    /// Whether to print the retry status beside the hint. The status card has
    /// its own row of facts to put it in.
    var showsStatus = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                DegradedMark()
                Text(presentation.headline)
                    .font(.system(size: 13, weight: .bold))
                Spacer(minLength: 0)
                if showsStatus {
                    Text(presentation.statusValue)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            Text(presentation.reassurance ?? presentation.detail)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)

            DegradedHint(hint: presentation.hint)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(presentation.headline). \(presentation.reassurance ?? presentation.detail) "
                + presentation.hint
        )
    }
}

/// The mentioned-never-offered line (ui-spec §11).
struct DegradedHint: View {
    let hint: String

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "info.circle")
                .font(.system(size: 11))
            Text(hint)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
        .background(
            DegradedStyle.tint.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 7)
        )
    }
}

/// The hatched dot. The same fill logic as the menu bar glyph will use: a shape
/// that is legible as Degraded with the colour taken away.
struct DegradedMark: View {
    var diameter: CGFloat = 10

    var body: some View {
        Circle()
            .strokeBorder(DegradedStyle.tint, lineWidth: 1.5)
            .background {
                Circle()
                    .fill(DegradedStyle.tint.opacity(0.2))
                    .overlay {
                        DiagonalHatch(spacing: 2.5)
                            .stroke(DegradedStyle.tint, lineWidth: 0.9)
                            .clipShape(Circle())
                    }
            }
            .frame(width: diameter, height: diameter)
            .accessibilityHidden(true)
    }
}

/// The main window's header when enforcement is unverified and **no Commitment
/// is running** — ADR 0018's fail-open case.
///
/// It gets a header of its own rather than only a ribbon line because it is the
/// worst state the product has: Retreat is not blocking, and the person may
/// believe otherwise. Nothing here starts, retries or dismisses anything; the
/// daemon is already retrying, and the honest thing to do is say so.
struct UnverifiedEnforcementView: View {
    let presentation: DegradedPresentation

    var body: some View {
        DegradedBanner(presentation: presentation)
            .padding(EdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 18))
            .background { DegradedSurface() }
            .overlay(alignment: .bottom) { Divider() }
    }
}

// MARK: - Previews
// Debug-only; none of this ships.
#if DEBUG

#Preview("Degraded — every reason, no Commitment running") {
    VStack(spacing: 0) {
        ForEach(DegradedReason.allCases, id: \.self) { reason in
            UnverifiedEnforcementView(
                presentation: .describing(reason, subject: .noCommitment)
            )
        }
    }
    .frame(width: 780)
}

#Preview("Degraded — the hatch on its own") {
    DegradedSurface()
        .frame(width: 320, height: 120)
}

#endif
