import SwiftUI

/// Settings: two tabs, each preference stating its one caveat once
/// (ux-overhaul wireframes). The view is built from
/// ``SettingsSection/allCases`` so it cannot quietly grow a third.
struct SettingsView: View {
    @Bindable var model: SettingsModel
    let setup: OnboardingModel

    var body: some View {
        TabView {
            ForEach(SettingsSection.allCases) { section in
                content(for: section)
                    .tabItem { Label(section.title, systemImage: section.systemImage) }
                    .tag(section)
            }
        }
        .frame(width: 460)
        .scenePadding()
        .containerBackground(Palette.content, for: .window)
        // Asked each time Settings opens, because the login item can be turned
        // off in System Settings without Retreat being told.
        .task { model.reconcileLoginItem() }
    }

    @ViewBuilder
    private func content(for section: SettingsSection) -> some View {
        switch section {
        case .general: general
        case .about: about
        }
    }

    // MARK: - General

    private var general: some View {
        Form {
            Section {
                Toggle(SettingsCopy.showMenuBarExtra, isOn: $model.showsMenuBarExtra)
                Toggle(SettingsCopy.launchAtLogin, isOn: $model.launchesAtLogin)
                // One shared caveat for the two visibility preferences
                // (story 66) — not a full paragraph under each.
                note(SettingsCopy.visibilityNote)

                if let problem = model.loginItemProblem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section {
                Toggle(SettingsCopy.loadWebsiteIcons, isOn: $model.loadsWebsiteIcons)
                note(SettingsCopy.iconsNote)
            }

            Section {
                Toggle(SettingsCopy.checkForUpdates, isOn: $model.checksForUpdatesAutomatically)
                // ADR 0016 in one line. Ticket 0015 owns everything that
                // happens after the check.
                note(SettingsCopy.updatesNote)

                HStack(spacing: 10) {
                    Button(SettingsCopy.checkNow) { model.checkForUpdatesNow() }
                    if let lastChecked = model.lastCheckedText() {
                        Text(lastChecked)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - About

    private var about: some View {
        Form {
            // The badge signs About — the one other place the brand mark
            // appears outside a moment (screens.html, Settings).
            Section {
                VStack(spacing: 8) {
                    CairnBadge(size: 44)
                    Text("Retreat")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
            }

            Section {
                LabeledContent(SettingsCopy.versionLabel, value: model.about.versionText)
                LabeledContent(SettingsCopy.licenceLabel, value: AboutInfo.licence)
                Link(SettingsCopy.sourceTitle, destination: AboutInfo.source)
                note(SettingsCopy.openSource)
                DiagnosticsButton(model: setup)
            }

            // The resistance boundary's permanent home (ADR 0001): the welcome
            // states it as one clause, and this is where the full statement
            // lives.
            Section {
                note(SettingsCopy.resistanceBoundary)
            }

            // The supported uninstall lives here rather than in a tab of its
            // own: About is where a person looks for what this app is and how
            // to be rid of it.
            if model.canUninstall {
                Section {
                    Button(UninstallCopy.menuItem) { model.beginUninstall() }
                    note(UninstallCopy.settingsNote)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Previews
// Debug-only; none of this ships.
#if DEBUG

#Preview("Settings") {
    SettingsView(
        model: SettingsModel(
            store: SampleCollection.emptyStore(),
            loginItem: PreviewLoginItem(),
            updateChecks: NoUpdater()
        ),
        setup: OnboardingPreviewFixtures.model()
    )
}

/// A login item that accepts everything and registers nothing, so a preview
/// cannot add Retreat to anybody's login items.
@MainActor
private struct PreviewLoginItem: LoginItemRegistering {
    var status: LoginItemStatus { .notRegistered }
    func setEnabled(_ enabled: Bool) throws {}
}

#endif
