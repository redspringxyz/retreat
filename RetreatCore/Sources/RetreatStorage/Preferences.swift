import Foundation

/// Every preference Retreat has (ui-spec §13). Nothing here can weaken
/// enforcement: these are visibility and convenience choices only.
public struct Preferences: Hashable, Sendable, Codable {
    /// Show the menu-bar extra while Retreat is running.
    public var showsMenuBarExtra: Bool

    /// Start the menu-bar extra at login. **Off by default** (story 65) and
    /// affects visibility only — never enforcement (story 66). Registering
    /// with the system is ticket 0013's job; this is just the stored choice.
    public var launchesAtLogin: Bool

    /// Contact listed websites and icon hosts only after opt-in.
    public var loadsWebsiteIcons: Bool

    /// Automatic discovery remains separate from installation.
    public var checksForUpdatesAutomatically: Bool

    public init(
        showsMenuBarExtra: Bool = true,
        launchesAtLogin: Bool = false,
        loadsWebsiteIcons: Bool = false,
        checksForUpdatesAutomatically: Bool = true
    ) {
        self.showsMenuBarExtra = showsMenuBarExtra
        self.launchesAtLogin = launchesAtLogin
        self.loadsWebsiteIcons = loadsWebsiteIcons
        self.checksForUpdatesAutomatically = checksForUpdatesAutomatically
    }
}

extension Preferences {
    /// Decoded key by key so that a preference added in a later version reads
    /// back as its default instead of making the whole file unreadable. Every
    /// default is the safe one — notably launch-at-login off.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Preferences()
        self.init(
            showsMenuBarExtra: try container.decodeIfPresent(
                Bool.self, forKey: .showsMenuBarExtra) ?? defaults.showsMenuBarExtra,
            launchesAtLogin: try container.decodeIfPresent(
                Bool.self, forKey: .launchesAtLogin) ?? defaults.launchesAtLogin,
            loadsWebsiteIcons: try container.decodeIfPresent(Bool.self, forKey: .loadsWebsiteIcons) ?? false,
            checksForUpdatesAutomatically: try container.decodeIfPresent(
                Bool.self, forKey: .checksForUpdatesAutomatically)
                ?? defaults.checksForUpdatesAutomatically
        )
    }
}

/// The on-disk shape of ``Preferences``, versioned separately from the
/// collection so an unreadable collection never costs the user their settings.
struct StoredPreferences: StoredDocument {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    var preferences: Preferences

    init(preferences: Preferences) {
        self.schemaVersion = Self.currentSchemaVersion
        self.preferences = preferences
    }
}
