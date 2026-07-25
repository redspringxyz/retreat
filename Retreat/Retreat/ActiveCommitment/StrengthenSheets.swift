import RetreatCore
import RetreatStorage
import SwiftUI

/// The three strengthen dialogs, and the chooser that offers all three.
///
/// Each one states the same truth before its confirm button: what you add stays
/// in Scope until the End Time (ADR 0005, ui-spec §10). The confirmation is a
/// plain, explicit button rather than the activation flow's press-and-hold —
/// starting a Commitment is the irreversible step that needs protecting from
/// reflex, while strengthening one only ever moves in the direction the user
/// already committed to. Making both feel equally heavy would train people to
/// push through the heavy one.
struct StrengthenSheet: View {
    @Bindable var model: ActiveCommitmentModel
    let sheet: ActiveCommitmentModel.Sheet

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider()
            content
                .padding(EdgeInsets(top: 20, leading: 24, bottom: 20, trailing: 24))
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 520, height: 560)
    }

    @ViewBuilder
    private var content: some View {
        switch sheet {
        case .chooser:
            StrengthenChooserView(model: model)
        case .verb(.addWebsites):
            AddWebsitesToScopeView(model: model)
        case .verb(.addGroups):
            AddGroupsToScopeView(model: model)
        case .verb(.extend):
            ExtendEndTimeView(model: model)
        }
    }

    private var titleBar: some View {
        ZStack {
            Text(ActiveCommitmentCopy.strengthenWindowTitle)
                .font(.system(size: 13, weight: .semibold))
            HStack {
                Spacer()
                Button(ActivationCopy.cancelTitle, action: model.dismissSheet)
                    .buttonStyle(.link)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(EdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 14))
    }
}

// MARK: - Chooser

/// Where every start entry point lands while a Commitment is running
/// (ADR 0006, story 30). It says so, rather than silently doing something other
/// than what the button promised.
struct StrengthenChooserView: View {
    @Bindable var model: ActiveCommitmentModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StrengthenHeading(
                title: ActiveCommitmentCopy.strengthenChooserTitle,
                subtitle: ActiveCommitmentCopy.strengthenChooserSubtitle
            )

            ForEach(StrengthenVerb.allCases) { verb in
                Button {
                    model.present(verb)
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: verb.systemImage)
                            .font(.system(size: 16))
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verb.title)
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(verb.subtitle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(EdgeInsets(top: 12, leading: 13, bottom: 12, trailing: 13))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            }

            IrreversibilityNotice()
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Add Websites

struct AddWebsitesToScopeView: View {
    @Bindable var model: ActiveCommitmentModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StrengthenHeading(
                title: ActiveCommitmentCopy.addWebsitesTitle,
                subtitle: ActiveCommitmentCopy.addWebsitesSubtitle
            )

            typedEntry

            SectionHeading(ActiveCommitmentCopy.addWebsitesCollectionHeading)
            collectionList

            if !model.pendingWebsiteAdditions.isEmpty {
                SectionHeading(ActiveCommitmentCopy.addWebsitesStagedHeading)
                FlowingDomains(domains: model.pendingWebsiteAdditions)
            }

            Spacer(minLength: 0)
            IrreversibilityNotice()
            CommandProblem(model: model)

            StrengthenFooter(
                model: model,
                title: ActiveCommitmentCopy.addWebsitesConfirm,
                isEnabled: model.canConfirmAddWebsites,
                unavailableNote: model.pendingWebsiteAdditions.isEmpty
                    ? ActiveCommitmentCopy.nothingNewChosen : nil
            ) {
                await model.confirmAddWebsites()
            }
        }
    }

    private var typedEntry: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField(
                    ActiveCommitmentCopy.typedWebsitePrompt,
                    text: $model.typedWebsite,
                    prompt: Text(ActiveCommitmentCopy.typedWebsitePrompt)
                )
                .textFieldStyle(.roundedBorder)
                .onSubmit(model.resolveTypedWebsite)

                Button(ActiveCommitmentCopy.typedWebsiteAdd, action: model.resolveTypedWebsite)
                    .disabled(
                        model.typedWebsite.trimmingCharacters(in: .whitespaces).isEmpty
                    )
            }

            if let addition = model.typedAddition {
                // Visible normalization: nothing enters the Scope until the user
                // has seen the domain that will actually be added (ADR 0002).
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(addition.summary.sentences, id: \.self) { sentence in
                        Text(.init(sentence))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if addition.offersSubdomainChoice {
                        subdomainChoice(addition)
                    }
                    Text(ActiveCommitmentCopy.typedWebsiteAlsoSaved)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(ActivationCopy.cancelTitle, action: model.clearTypedWebsite)
                        .buttonStyle(.link)
                        .font(.system(size: 11.5))
                }
                .padding(EdgeInsets(top: 9, leading: 11, bottom: 9, trailing: 11))
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            }

            if let problem = model.typedWebsiteProblem {
                Label(problem, systemImage: "info.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func subdomainChoice(_ addition: PendingWebsiteAddition) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            choiceRow(.registrableDomain, addition: addition)
            if addition.narrowCandidate != nil {
                choiceRow(.narrowerSubdomain, addition: addition)
            }
        }
    }

    private func choiceRow(
        _ choice: SubdomainChoice,
        addition: PendingWebsiteAddition
    ) -> some View {
        Button {
            model.chooseTypedSubdomain(choice)
        } label: {
            HStack(alignment: .top, spacing: 7) {
                Image(
                    systemName: addition.choice == choice
                        ? "largecircle.fill.circle" : "circle"
                )
                .font(.system(size: 12))
                Text(addition.candidateDetail(for: choice))
                    .font(.system(size: 11.5))
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var collectionList: some View {
        let available = model.websitesAvailableToAdd
        if available.isEmpty {
            Text(ActiveCommitmentCopy.addWebsitesEmptyCollection)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(available) { website in
                        Toggle(
                            isOn: Binding(
                                get: { model.isChosen(website.domain) },
                                set: { _ in model.toggleCollectionWebsite(website.domain) }
                            )
                        ) {
                            Text(website.domain.name)
                                .font(.system(size: 12.5, design: .monospaced))
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 150)
        }
    }
}

// MARK: - Add Groups

struct AddGroupsToScopeView: View {
    @Bindable var model: ActiveCommitmentModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StrengthenHeading(
                title: ActiveCommitmentCopy.addGroupsTitle,
                subtitle: ActiveCommitmentCopy.addGroupsSubtitle
            )

            groupChoices
            resolution

            Spacer(minLength: 0)
            IrreversibilityNotice()
            CommandProblem(model: model)

            StrengthenFooter(
                model: model,
                title: ActiveCommitmentCopy.addGroupsConfirm,
                isEnabled: model.canConfirmAddGroups,
                unavailableNote: unavailableNote
            ) {
                await model.confirmAddGroups()
            }
        }
    }

    private var unavailableNote: String? {
        guard let preview = model.groupAdditionPreview else { return nil }
        return preview.addsNothing ? ActiveCommitmentCopy.addGroupsNothingNew : nil
    }

    private var groupChoices: some View {
        VStack(alignment: .leading, spacing: 6) {
            // All Websites is a positive, explicit choice here too — never the
            // meaning of picking nothing (ADR 0003).
            Toggle(isOn: allWebsitesBinding) {
                HStack(spacing: 6) {
                    Text(ActivationCopy.allWebsites)
                        .font(.system(size: 13, weight: .semibold))
                    Text(counted(model.collectionWebsiteCount, "Website", "Websites"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)

            Text(ActivationCopy.orSelectGroups)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)

            ForEach(model.groups) { group in
                Toggle(
                    isOn: Binding(
                        get: { model.groupSelection.isChosen(group.id) },
                        set: { _ in model.groupSelection.toggleGroup(group.id) }
                    )
                ) {
                    HStack(spacing: 6) {
                        Text(group.name)
                            .font(.system(size: 12.5))
                        Text("\(model.websiteCount(inGroup: group.id))")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                }
                .toggleStyle(.checkbox)
            }
        }
    }

    private var allWebsitesBinding: Binding<Bool> {
        Binding(
            get: { model.groupSelection.choosesAllWebsites },
            set: { isOn in if isOn { model.groupSelection.chooseAllWebsites() } }
        )
    }

    /// The concrete Websites the choice resolves to, shown **before** confirm
    /// (ui-spec §9, story 37).
    @ViewBuilder
    private var resolution: some View {
        if let preview = model.groupAdditionPreview {
            VStack(alignment: .leading, spacing: 8) {
                if !preview.newToScope.isEmpty {
                    SectionHeading(ActiveCommitmentCopy.addGroupsNewHeading)
                    FlowingDomains(domains: preview.newToScope)
                }
                if !preview.alreadyInScope.isEmpty {
                    SectionHeading(ActiveCommitmentCopy.addGroupsAlreadyHeading)
                    FlowingDomains(domains: preview.alreadyInScope)
                        .opacity(0.55)
                }
            }
        }
    }
}

// MARK: - Extend

struct ExtendEndTimeView: View {
    @Bindable var model: ActiveCommitmentModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StrengthenHeading(
                title: ActiveCommitmentCopy.extendTitle,
                subtitle: ActiveCommitmentCopy.extendSubtitle
            )

            currentFacts

            if let reason = model.extensionUnavailableReason {
                // The boundary is reached: say *why* the control is unavailable
                // rather than letting it disappear (ui-spec §9, ADR 0004).
                Label(reason, systemImage: "checkmark.seal")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                options
                newEndTime
            }

            Spacer(minLength: 0)
            if model.extensionUnavailableReason == nil { IrreversibilityNotice() }
            CommandProblem(model: model)

            if model.extensionUnavailableReason == nil {
                StrengthenFooter(
                    model: model,
                    title: ActiveCommitmentCopy.extendConfirm,
                    isEnabled: model.canConfirmExtension,
                    unavailableNote: model.chosenExtension == nil
                        ? ActiveCommitmentCopy.extendChooseAmount : nil
                ) {
                    await model.confirmExtension()
                }
            } else {
                HStack {
                    Spacer()
                    Button(ActiveCommitmentCopy.dismissTitle, action: model.dismissSheet)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private var currentFacts: some View {
        HStack(spacing: 24) {
            labelled(ActiveCommitmentCopy.endTimeHeading, model.endTimeText ?? "")
            labelled(ActiveCommitmentCopy.boundaryHeading, model.boundaryText ?? "")
            Spacer(minLength: 0)
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeading(ActiveCommitmentCopy.extendAmountHeading)
            HStack(spacing: 8) {
                ForEach(model.extensionOptions) { option in
                    Button(option.title) { model.choose(option) }
                        .buttonStyle(.bordered)
                        .tint(model.chosenExtension == option ? .accentColor : nil)
                }
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private var newEndTime: some View {
        if let text = model.endTimeAfterExtensionText {
            VStack(alignment: .leading, spacing: 2) {
                SectionHeading(ActiveCommitmentCopy.extendNewEndTimeHeading)
                HStack(spacing: 5) {
                    Text(text)
                        .font(.system(size: 18, weight: .bold))
                    Text("(\(ProjectedEndTimeFormatter.projectedQualifier))")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .help(ProjectedEndTimeFormatter.poweredOffCaveat)
                        .accessibilityLabel(ProjectedEndTimeFormatter.poweredOffCaveat)
                }
            }
        }
    }

    private func labelled(_ heading: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(heading.uppercased())
                .font(.system(size: 9.5, weight: .semibold))
                .kerning(0.7)
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Shared chrome

struct StrengthenHeading: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 19, weight: .bold))
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SectionHeading: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9.5, weight: .semibold))
            .kerning(0.7)
            .foregroundStyle(.tertiary)
    }
}

/// The sentence every strengthen confirmation carries (ADR 0005, ui-spec §10).
struct IrreversibilityNotice: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "arrow.forward.circle")
                .font(.system(size: 12))
            Text(ActiveCommitmentCopy.irreversibleUntilEndTime)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .padding(EdgeInsets(top: 9, leading: 11, bottom: 9, trailing: 11))
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct CommandProblem: View {
    let model: ActiveCommitmentModel

    var body: some View {
        if let problem = model.commandProblem {
            Label(problem, systemImage: "exclamationmark.circle")
                .font(.system(size: 11.5))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct StrengthenFooter: View {
    let model: ActiveCommitmentModel
    let title: String
    let isEnabled: Bool
    var unavailableNote: String?
    let action: () async -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let unavailableNote {
                Text(unavailableNote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(ActivationCopy.cancelTitle, action: model.dismissSheet)
            Button(title) { Task { await action() } }
                .buttonStyle(.borderedProminent)
                .disabled(!isEnabled)
                .keyboardShortcut(.defaultAction)
        }
    }
}

// MARK: - Previews
// Debug-only; none of this ships.
#if DEBUG

#Preview("Strengthen — chooser (where every start entry point lands)") {
    StrengthenSheet(model: SampleCollection.activeModel(), sheet: .chooser)
}

#Preview("Strengthen — Add Websites") {
    StrengthenSheet(model: SampleCollection.activeModel(), sheet: .verb(.addWebsites))
}

#Preview("Strengthen — Add Websites, one typed in") {
    @Previewable @State var model = SampleCollection.activeModel()
    StrengthenSheet(model: model, sheet: .verb(.addWebsites))
        .task {
            model.typedWebsite = "https://www.tumblr.com/dashboard"
            model.resolveTypedWebsite()
        }
}

#Preview("Strengthen — Add Groups, resolved now") {
    @Previewable @State var model = SampleCollection.activeModel()
    StrengthenSheet(model: model, sheet: .verb(.addGroups))
        .task {
            if let news = model.groups.first(where: { $0.name == "News" }) {
                model.groupSelection.toggleGroup(news.id)
            }
        }
}

#Preview("Strengthen — Extend the End Time") {
    @Previewable @State var model = SampleCollection.activeModel()
    StrengthenSheet(model: model, sheet: .verb(.extend))
        .task {
            if let first = model.extensionOptions.first { model.choose(first) }
        }
}

#Preview("Strengthen — Extend, boundary reached") {
    StrengthenSheet(
        model: SampleCollection.activeModel(atActivationBoundary: true),
        sheet: .verb(.extend)
    )
}

#endif
