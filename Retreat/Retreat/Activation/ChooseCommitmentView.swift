import RetreatCore
import SwiftUI

/// Screen 1 — choose what to block and for how long (ux-overhaul wireframes).
///
/// The two decisions live on one screen because they are small and inform each
/// other; the footer shows the consequence live ("8 websites · until around
/// 4:30 PM") as the choice changes.
///
/// **All websites is a radio; groups are checkboxes** — the two selection
/// models look different because they are different (ADR 0003: All Websites is
/// a positive choice, never the meaning of picking nothing). Empty groups are
/// dimmed with their zero count, not selectable-then-scolded.
struct ChooseCommitmentView: View {
    @Bindable var model: ActivationFlowModel
    var formatter = ProjectedEndTimeFormatter()

    @FocusState private var isCustomFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                block
                duration
            }
            .padding(EdgeInsets(top: 20, leading: 26, bottom: 22, trailing: 26))

            Divider()
            footer
        }
    }

    // MARK: - Block

    private var block: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel(ActivationCopy.blockHeading)

            choiceRow(
                isOn: model.selectionDraft.choosesAllWebsites,
                style: .radio,
                action: { model.selectionDraft.chooseAllWebsites() }
            ) {
                Text(ActivationCopy.allWebsites)
                Spacer(minLength: 8)
                count(model.websites.count)
            }

            ForEach(model.groups) { group in
                let websiteCount = model.websiteCount(inGroup: group.id)
                choiceRow(
                    isOn: model.selectionDraft.isChosen(group.id),
                    style: .checkbox,
                    isEnabled: websiteCount > 0,
                    action: { model.selectionDraft.toggleGroup(group.id) }
                ) {
                    Text(group.name)
                    Spacer(minLength: 8)
                    count(websiteCount)
                }
            }
        }
    }

    // MARK: - For

    private var duration: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel(ActivationCopy.forHeading)

            Picker(selection: $model.duration.mode) {
                ForEach(DurationPreset.allCases) { preset in
                    Text(preset.title).tag(DurationChoice.Mode.preset(preset))
                }
                Text(ActivationCopy.customDuration).tag(DurationChoice.Mode.custom)
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            // Choosing Custom keeps this screen; the field arrives prefilled
            // with the preset the user was on, focused so typing replaces it
            // — nothing starts from zero (screens.html, custom duration).
            .onChange(of: model.duration.mode) { old, new in
                guard case .custom = new else { return }
                model.duration.switchToCustom(from: old)
                isCustomFieldFocused = true
            }

            if model.duration.isCustom {
                HStack(spacing: 11) {
                    TextField(
                        ActivationCopy.customDuration,
                        text: $model.duration.customText,
                        prompt: Text(ActivationCopy.customDurationPrompt)
                    )
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .frame(width: 110)
                    .focused($isCustomFieldFocused)
                    // Over the limit — or otherwise unusable — the field wears
                    // the ochre ring and the constraint is stated in words
                    // beside it. No scolding dialog; Review simply stays
                    // disabled until the duration fits.
                    .overlay {
                        if model.duration.problem != nil {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(DegradedStyle.tint, lineWidth: 1)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .strokeBorder(
                                            DegradedStyle.tint.opacity(0.22),
                                            lineWidth: 3
                                        )
                                        .padding(-3)
                                )
                        }
                    }
                    .accessibilityLabel("Custom duration, hours and minutes")

                    // The echo: the parse in prose, the constraint in ochre,
                    // or what the field accepts while it is empty.
                    if let problem = model.duration.problem {
                        Text(problem)
                            .font(.callout)
                            .foregroundStyle(DegradedStyle.tint)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let duration = model.duration.duration {
                        Text(DurationChoice.text(for: duration))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(ActivationCopy.customDurationHint)
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if let summary = model.chooseSummary(formatter: formatter) {
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(ActivationCopy.cancelTitle, action: model.cancel)
                .keyboardShortcut(.cancelAction)
            Button(ActivationCopy.reviewTitle) {
                Task { await model.continueToReview() }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canReview)
        }
        .padding(EdgeInsets(top: 12, leading: 26, bottom: 14, trailing: 26))
        .background(Palette.chrome)
    }

    // MARK: - Pieces

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }

    private func count(_ websites: Int) -> some View {
        Text(counted(websites, "website", "websites"))
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    private enum ChoiceStyle {
        case radio
        case checkbox
    }

    /// One selectable row. Real toggle semantics for accessibility: the mark
    /// is drawn, but the row reads as selected or not.
    private func choiceRow(
        isOn: Bool,
        style: ChoiceStyle,
        isEnabled: Bool = true,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> some View
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                mark(isOn: isOn, style: style)
                content()
            }
            .padding(EdgeInsets(top: 9, leading: 12, bottom: 9, trailing: 12))
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        isOn ? Palette.accent : Palette.line,
                        lineWidth: isOn ? 1.5 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }

    @ViewBuilder
    private func mark(isOn: Bool, style: ChoiceStyle) -> some View {
        switch style {
        case .radio:
            Image(systemName: isOn ? "largecircle.filled.circle" : "circle")
                .foregroundStyle(isOn ? Color.accentColor : .secondary)
        case .checkbox:
            Image(systemName: isOn ? "checkmark.square.fill" : "square")
                .foregroundStyle(isOn ? Color.accentColor : .secondary)
        }
    }
}
