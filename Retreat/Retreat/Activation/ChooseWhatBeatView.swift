import RetreatCore
import SwiftUI

/// Beat 1 — what should be unavailable (ui-spec §8, ADR 0003).
///
/// **All Websites** sits at the top as its own positive choice, separated from
/// the Groups by an explicit "or select Groups" divider. There is no state in
/// which picking nothing quietly means everything: Continue is not live until
/// the user has chosen, and the count beside each row says what the choice
/// currently resolves to.
struct ChooseWhatBeatView: View {
    @Bindable var model: ActivationFlowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ActivationProgressRail(currentBeat: 1)
            ActivationBeatHeader(
                title: ActivationCopy.whatTitle,
                subtitle: ActivationCopy.whatSubtitle
            )

            ScrollView {
                VStack(spacing: 9) {
                    allWebsitesRow
                    if !model.groups.isEmpty {
                        Text(ActivationCopy.orSelectGroups)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .textCase(.uppercase)
                            .padding(.vertical, 2)
                        ForEach(model.groups) { group in
                            groupRow(group)
                        }
                    }
                }
            }
            .frame(maxHeight: 260)

            if let problem = model.whatBeatProblem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ActivationBeatFooter(
                leading: AnyView(
                    Text(ActivationCopy.stepIndicator(1))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                ),
                continueTitle: ActivationCopy.continueTitle,
                isContinueEnabled: model.canContinueFromWhat,
                onContinue: model.continueFromWhat
            )
        }
    }

    private var allWebsitesRow: some View {
        choiceRow(
            title: ActivationCopy.allWebsites,
            detail: counted(model.websites.count, "Website", "Websites"),
            isChosen: model.selectionDraft.choosesAllWebsites,
            isEmphasized: true
        ) {
            model.selectionDraft.chooseAllWebsites()
        }
    }

    private func groupRow(_ group: RetreatCore.Group) -> some View {
        choiceRow(
            title: group.name,
            detail: "\(model.websiteCount(inGroup: group.id))",
            isChosen: model.selectionDraft.isChosen(group.id),
            isEmphasized: false
        ) {
            model.selectionDraft.toggleGroup(group.id)
        }
    }

    private func choiceRow(
        title: String,
        detail: String,
        isChosen: Bool,
        isEmphasized: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: isChosen ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15))
                    .foregroundStyle(isChosen ? Color.accentColor : Color.secondary)
                Text(title)
                    .font(.system(size: isEmphasized ? 14 : 13.5, weight: isEmphasized ? .semibold : .regular))
                Spacer(minLength: 8)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(EdgeInsets(top: 13, leading: 16, bottom: 13, trailing: 16))
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isChosen ? Color.accentColor.opacity(0.10) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(
                        isChosen ? Color.accentColor : Color.secondary.opacity(0.30),
                        lineWidth: isChosen ? 1.5 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? [.isSelected] : [])
    }
}
