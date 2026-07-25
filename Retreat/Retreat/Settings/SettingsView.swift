import SwiftUI

/// Settings (ui-spec §13). Three sections, and the view is built from
/// ``SettingsSection/allCases`` so it cannot quietly grow a fourth.
struct SettingsView: View {
    @Bindable var model: SettingsModel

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
        // Asked each time Settings opens, because the login item can be turned
        // off in System Settings without Retreat being told.
        .task { model.reconcileLoginItem() }
    }

    @ViewBuilder
    private func content(for section: SettingsSection) -> some View {
        switch section {
        case .menuBar: menuBar
        case .updates: updates
        case .about: about
        }
    }

    // MARK: - Menu bar

    private var menuBar: some View {
        Form {
            Section {
                Toggle(SettingsCopy.showMenuBarExtra, isOn: $model.showsMenuBarExtra)
                note(SettingsCopy.showMenuBarExtraNote)
            }

            Section {
                Toggle(SettingsCopy.launchAtLogin, isOn: $model.launchesAtLogin)
                // Story 66, next to the switch it is about — not buried in a
                // help page nobody opens.
                note(SettingsCopy.launchAtLoginNote)

                if let problem = model.loginItemProblem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Updates

    private var updates: some View {
        Form {
            Section {
                Toggle(SettingsCopy.checkForUpdates, isOn: $model.checksForUpdatesAutomatically)
                // ADR 0016. Ticket 0015 owns everything that happens after the
                // check; what the user is told here is already settled.
                note(SettingsCopy.updatesNote)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - About

    private var about: some View {
        Form {
            Section {
                LabeledContent(SettingsCopy.versionLabel, value: model.about.versionText)
                LabeledContent(SettingsCopy.licenceLabel, value: AboutInfo.licence)
                Link(SettingsCopy.sourceTitle, destination: AboutInfo.source)
                note(SettingsCopy.openSource)
            }

            // The supported uninstall lives here rather than in a fourth
            // Settings section: ``SettingsSection`` is closed at three on
            // purpose (ui-spec §13), and About is where a person looks for
            // what this app is and how to be rid of it.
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
            .font(.system(size: 11.5))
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
        )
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
