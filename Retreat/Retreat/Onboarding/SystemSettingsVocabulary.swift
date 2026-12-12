import Foundation

/// The words System Settings itself uses for the places Retreat's approvals
/// live, on the macOS versions Retreat runs on.
///
/// macOS 26 renamed the per-app background-items section: what macOS 15 calls
/// "Allow in the Background" is "App Background Activity" from 26 on (Apple's
/// Login Items & Extensions guide, mtusr003, in its 15 and 26 editions). Copy
/// that names the old heading on a newer Mac sends someone hunting for words
/// that are not on their screen — the same drift that once pointed people at
/// Privacy & Security (issue #55). So every sentence that names the section
/// asks here, and the copy sweeps read ``sampleMajorVersions`` so both
/// vocabularies stay under test.
///
/// The pane itself — General ▸ Login Items & Extensions — and the ⓘ next to
/// Network Extensions kept their names through the rename, so only the
/// background section varies.
enum SystemSettingsVocabulary {
    /// The macOS this process is running on — the vocabulary the person is
    /// actually looking at.
    nonisolated static var currentMajorVersion: Int {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    }

    /// One major version per vocabulary the copy can speak, so a corpus sweep
    /// covers each of them rather than only the machine the tests ran on.
    nonisolated static var sampleMajorVersions: [Int] { [15, 26, 27] }

    /// The Login Items & Extensions section holding the per-app background
    /// switch — where background protection is approved.
    nonisolated static func backgroundSection(onMacOS major: Int = currentMajorVersion) -> String {
        switch major {
        case 15: "Allow in the Background"
        case 26: "App Background Activity"
        default: "background items"
        }
    }
}
