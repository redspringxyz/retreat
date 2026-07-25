import RetreatCore
import SwiftUI

/// The status line across the top of the main window: one truth, shown the same
/// way here and (from ticket 0013) in the menu bar.
struct EnforcementRibbonView: View {
    let ribbon: EnforcementRibbon

    var body: some View {
        HStack(spacing: 8) {
            if ribbon.tone == .degraded {
                // The same hatched mark the status card carries, so one state
                // has one appearance wherever it is shown (ticket 0011).
                DegradedMark(diameter: 9)
            } else {
                Circle()
                    .fill(tint)
                    .frame(width: 8, height: 8)
            }
            Text(ribbon.label)
                .font(.system(size: 12, weight: .semibold))
            Text("— \(ribbon.detail)")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            if ribbon.namesAnEndTime {
                // The info affordance behind every projected End Time
                // (App Map decision #3).
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .help(ProjectedEndTimeFormatter.poweredOffCaveat)
                    .accessibilityLabel(ProjectedEndTimeFormatter.poweredOffCaveat)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background {
            // Degraded gets the hatch here too: on the collection window this
            // ribbon is the only thing saying it (App Map decision #2).
            if ribbon.tone == .degraded {
                DegradedSurface()
            } else {
                tint.opacity(0.10)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(ribbon.label). \(ribbon.detail)")
    }

    private var tint: Color {
        switch ribbon.tone {
        case .setup: .secondary
        case .ready: .blue
        case .active: .green
        // Amber, never red: enforcement may still be working (decision #2).
        case .degraded: DegradedStyle.tint
        }
    }
}

/// The light persistent hint the collection carries while a Commitment runs:
/// edits are welcome, and they land on future Commitments (ui-spec §7).
struct ActiveCommitmentHintView: View {
    let hint: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "info.circle")
                .font(.system(size: 11))
            Text(hint)
                .font(.system(size: 11.5))
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(.quaternary.opacity(0.5))
    }
}

// Previews and their sample data are debug-only; none of this ships.
#if DEBUG

#Preview("Ribbon states") {
    VStack(spacing: 0) {
        EnforcementRibbonView(ribbon: .describing(.idle))
        EnforcementRibbonView(ribbon: .describing(.setupIncomplete))
        EnforcementRibbonView(ribbon: .describing(.active(SampleCollection.commitment())))
        EnforcementRibbonView(
            ribbon: .describing(.active(SampleCollection.commitment(health: .degraded)))
        )
        ActiveCommitmentHintView(
            hint: EnforcementRibbon.collectionEditHint(
                for: .active(SampleCollection.commitment())
            ) ?? ""
        )
    }
    .frame(width: 640)
}

#endif
