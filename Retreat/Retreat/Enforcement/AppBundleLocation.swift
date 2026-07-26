import Foundation

/// Where this copy of Retreat is running from, as the two privileged mechanisms
/// judge it.
///
/// One answer for both of them, in one place, because both once used the same
/// wrong one. `OSSystemExtensionManager` refuses an app outside `/Applications`
/// and `SMAppService` reports its daemon as not found from there, so each of them
/// has an error that *might* mean "the app is in the wrong place" — and Retreat
/// spent its first real walkthrough telling someone running from
/// `/Applications/Retreat.app` to move Retreat to `/Applications` (issue #55).
///
/// So this is the cross-check, and both mechanisms consult it before anything
/// says a word about the app's location. It answers about a bundle it is handed
/// rather than reading `Bundle.main` itself, which is what makes the rule
/// testable without moving an app around.
enum AppBundleLocation {
    /// Whether macOS will consider this bundle to be installed.
    ///
    /// `/Applications` only: a per-user `~/Applications` is not the same place to
    /// macOS, and Retreat is a direct download that lands in `~/Downloads`
    /// (ADR 0008), so being somewhere else is an ordinary first-run state rather
    /// than something that has gone wrong.
    nonisolated static func isUnderApplications(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix("/Applications/")
    }
}
