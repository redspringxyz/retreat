import RetreatCore
import RetreatIPC
import RetreatStorage
import SwiftUI

/// The two strengthen surfaces (ux-overhaul wireframes): Add Websites — one
/// sheet, with a groups section inside it — and a compact Extend dialog.
///
/// Both only ever make the Commitment stricter. There is no control here that
/// stops, pauses, shortens or shrinks anything, and the model they drive has
/// no method that would serve one (ADR 0004). The one-way reminder appears
/// once inside each sheet, at the point of action.
struct StrengthenSheet: View {
    @Bindable var model: ActiveCommitmentModel
    let sheet: ActiveCommitmentModel.Sheet

    var body: some View {
        switch sheet {
        case .verb(.addWebsites):
            AddWebsitesSheet(model: model)
        case .verb(.extend):
            ExtendDialog(model: model)
        }
    }
}

/// The small uppercase label above a section.
struct SectionHeading: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }
}

// MARK: - Add Websites

/// Add more websites to what the running Commitment blocks — from the
/// collection, by group, or newly typed (stories 35–37).
private struct AddWebsitesSheet: View {
    @Bindable var model: ActiveCommitmentModel

    var body: some View {
        VStack(spacing: 0) {
            Text(ActiveCommitmentCopy.addWebsitesTitle)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(Palette.chrome)
            Divider().paletteLine()

            VStack(alignment: .leading, spacing: 14) {
                typedEntry
                collectionList

                if !model.groups.isEmpty {
                    groupsSection
                }

                if !model.pendingWebsiteAdditions.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        SectionHeading(ActiveCommitmentCopy.addWebsitesStagedHeading)
                        FlowingDomains(domains: model.pendingWebsiteAdditions)
                    }
                }

                // The one-way reminder, once, at the point of action.
                Label(ActiveCommitmentCopy.oneWayReminder, systemImage: "arrow.forward")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let problem = model.commandProblem {
                    Label(problem, systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(EdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20))
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().paletteLine()
            footer
        }
        .frame(width: 460)
        .background(Palette.content)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if model.pendingWebsiteAdditions.isEmpty {
                Text(ActiveCommitmentCopy.nothingNewChosen)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(ActivationCopy.cancelTitle, action: model.dismissSheet)
                .keyboardShortcut(.cancelAction)
            Button(ActiveCommitmentCopy.addWebsitesConfirm) {
                Task { await model.confirmAddWebsites() }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canConfirmAddWebsites)
        }
        .padding(EdgeInsets(top: 12, leading: 20, bottom: 14, trailing: 20))
        .background(Palette.chrome)
    }

    // MARK: Typed entry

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
                VStack(alignment: .leading, spacing: 5) {
                    if addition.input.lowercased() != addition.resolvedDomain.name {
                        Text("Will be added as \(addition.resolvedDomain.name).")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if addition.offersSubdomainChoice {
                        subdomainChoice(addition)
                    }
                    Text(ActiveCommitmentCopy.typedWebsiteAlsoSaved)
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(ActivationCopy.cancelTitle, action: model.clearTypedWebsite)
                        .buttonStyle(.link)
                        .font(.callout)
                }
                .padding(EdgeInsets(top: 9, leading: 11, bottom: 9, trailing: 11))
                .background(Palette.noteWash, in: RoundedRectangle(cornerRadius: 9))
            }

            if let problem = model.typedWebsiteProblem {
                Label(problem, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The subdomain question, inline: Retreat never silently broadens or
    /// narrows what was typed (ADR 0002).
    private func subdomainChoice(_ addition: PendingWebsiteAddition) -> some View {
        Picker(selection: Binding(
            get: { addition.choice },
            set: { model.chooseTypedSubdomain($0) }
        )) {
            Text(addition.registrableCandidate.name).tag(SubdomainChoice.registrableDomain)
            if let narrow = addition.narrowCandidate {
                Text(narrow.name).tag(SubdomainChoice.narrowerSubdomain)
            }
        } label: {
            EmptyView()
        }
        .pickerStyle(.radioGroup)
        .labelsHidden()
    }

    // MARK: Collection

    @ViewBuilder
    private var collectionList: some View {
        let available = model.websitesAvailableToAdd
        VStack(alignment: .leading, spacing: 5) {
            SectionHeading(ActiveCommitmentCopy.addWebsitesCollectionHeading)

            if available.isEmpty {
                Text(ActiveCommitmentCopy.addWebsitesEmptyCollection)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(available) { website in
                            Toggle(isOn: Binding(
                                get: { model.isChosen(website.domain) },
                                set: { _ in model.toggleCollectionWebsite(website.domain) }
                            )) {
                                Text(website.domain.name)
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
            }
        }
    }

    // MARK: Groups

    private var groupsSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            SectionHeading(ActiveCommitmentCopy.addWebsitesGroupsHeading)
            ForEach(model.groups) { group in
                Toggle(isOn: Binding(
                    get: { model.isGroupChosen(group.id) },
                    set: { _ in model.toggleGroup(group.id) }
                )) {
                    HStack(spacing: 6) {
                        Text(group.name)
                        Text(counted(model.websiteCount(inGroup: group.id), "website", "websites"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
            }
        }
    }
}

// MARK: - Extend

/// The boundary shown, not narrated (ux-overhaul wireframes): a compact dialog
/// with the started/limit facts on one line, offered amounts with the ones
/// past the boundary disabled, and the new end underneath.
private struct ExtendDialog: View {
    @Bindable var model: ActiveCommitmentModel

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(ActiveCommitmentCopy.extendTitle)
                        .font(.headline)
                    if let lead = model.extendLead {
                        Text(lead)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let reason = model.extensionUnavailableReason {
                    // At the limit, one sentence stands where the buttons would.
                    Text(reason)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    amounts
                    newEnd
                }

                // The one-way reminder, once, at the point of action.
                Label(ActiveCommitmentCopy.extendAccessibilityHint, systemImage: "arrow.forward")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if let problem = model.commandProblem {
                    Label(problem, systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(EdgeInsets(top: 16, leading: 20, bottom: 14, trailing: 20))
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().paletteLine()

            HStack(spacing: 10) {
                Spacer(minLength: 8)
                Button(ActivationCopy.cancelTitle, action: model.dismissSheet)
                    .keyboardShortcut(.cancelAction)
                if model.extensionUnavailableReason == nil {
                    Button(ActiveCommitmentCopy.extendConfirm) {
                        Task { await model.confirmExtension() }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canConfirmExtension)
                }
            }
            .padding(EdgeInsets(top: 12, leading: 20, bottom: 14, trailing: 20))
            .background(Palette.chrome)
        }
        .frame(width: 420)
        .background(Palette.content)
    }

    private var amounts: some View {
        HStack(spacing: 6) {
            ForEach(ExtensionOption.offered) { option in
                let isAvailable = model.isExtensionAvailable(option)
                let isChosen = model.chosenExtension == option
                Button(option.title) { model.choose(option) }
                    .buttonStyle(.bordered)
                    .tint(isChosen ? Color.accentColor : nil)
                    .disabled(!isAvailable)
            }
            // When less slack is left than the smallest preset, the remainder
            // itself is offered so the last minutes stay reachable.
            ForEach(model.extensionOptions.filter { !ExtensionOption.offered.contains($0) }) {
                option in
                Button(option.title) { model.choose(option) }
                    .buttonStyle(.bordered)
                    .tint(model.chosenExtension == option ? Color.accentColor : nil)
            }
        }
    }

    @ViewBuilder
    private var newEnd: some View {
        if let text = model.endTimeAfterExtensionText {
            HStack(spacing: 5) {
                Text("\(ActiveCommitmentCopy.extendNewEndPrefix) ")
                    .foregroundStyle(.secondary)
                    + Text(text).bold()
                Image(systemName: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .help(ProjectedEndTimeFormatter.poweredOffCaveat)
                    .accessibilityLabel(ProjectedEndTimeFormatter.poweredOffCaveat)
            }
        }
    }
}

// MARK: - Previews
// Debug-only; none of this ships.
#if DEBUG

#Preview("Add Websites") {
    StrengthenSheet(
        model: SampleCollection.activeModel(),
        sheet: .verb(.addWebsites)
    )
}

#Preview("Extend") {
    StrengthenSheet(
        model: SampleCollection.activeModel(),
        sheet: .verb(.extend)
    )
}

#Preview("Extend — at the 24-hour limit") {
    StrengthenSheet(
        model: SampleCollection.activeModel(atActivationBoundary: true),
        sheet: .verb(.extend)
    )
}

#endif
