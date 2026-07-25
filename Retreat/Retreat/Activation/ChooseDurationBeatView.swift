import RetreatCore
import SwiftUI

/// Beat 2 — how long (ui-spec §8, ADR 0004).
///
/// Presets plus a custom hours/minutes entry, and nothing else. There is no
/// date picker, no end-time field and no repeat option anywhere in this beat,
/// because v1 has exactly one timing model: a duration, capped at 24 hours.
struct ChooseDurationBeatView: View {
    @Bindable var model: ActivationFlowModel

    private let columns = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ActivationProgressRail(currentBeat: 2)
            ActivationBeatHeader(
                title: ActivationCopy.durationTitle,
                subtitle: ActivationCopy.durationSubtitle
            )

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(DurationPreset.allCases) { preset in
                    presetTile(preset)
                }
                customTile
            }

            if model.duration.isCustom {
                customEntry
            }

            if let problem = model.duration.problem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            }

            ActivationBeatFooter(
                leading: AnyView(
                    Text(ActivationCopy.stepIndicator(2))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                ),
                continueTitle: ActivationCopy.continueTitle,
                isContinueEnabled: model.canContinueFromDuration,
                onContinue: { Task { await model.continueFromDuration() } },
                onBack: model.goBack
            )
        }
    }

    private func presetTile(_ preset: DurationPreset) -> some View {
        tile(title: preset.title, isChosen: model.duration.isChosen(preset), isDashed: false) {
            model.duration.mode = .preset(preset)
        }
    }

    private var customTile: some View {
        tile(
            title: "\(ActivationCopy.customDuration)…",
            isChosen: model.duration.isCustom,
            isDashed: true
        ) {
            model.duration.mode = .custom
        }
    }

    private func tile(
        title: String,
        isChosen: Bool,
        isDashed: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: isChosen ? .bold : .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(isChosen ? Color.accentColor.opacity(0.12) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(
                            isChosen ? Color.accentColor : Color.secondary.opacity(0.30),
                            style: StrokeStyle(
                                lineWidth: isChosen ? 1.5 : 1,
                                dash: isDashed && !isChosen ? [4, 3] : []
                            )
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? [.isSelected] : [])
    }

    private var customEntry: some View {
        HStack(spacing: 10) {
            Text(ActivationCopy.customDuration.uppercased())
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)

            Stepper(value: $model.duration.customHours, in: 0...24) {
                field(value: model.duration.customHours, unit: "h")
            }
            .accessibilityLabel("Hours")

            Stepper(value: $model.duration.customMinutes, in: 0...59, step: 5) {
                field(value: model.duration.customMinutes, unit: "m")
            }
            .accessibilityLabel("Minutes")
        }
        .padding(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
        .background(RoundedRectangle(cornerRadius: 9).fill(.quaternary.opacity(0.25)))
    }

    private func field(value: Int, unit: String) -> some View {
        HStack(spacing: 4) {
            Text("\(value)")
                .font(.system(size: 14, design: .monospaced))
                .frame(minWidth: 26, alignment: .trailing)
            Text(unit)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }
}
