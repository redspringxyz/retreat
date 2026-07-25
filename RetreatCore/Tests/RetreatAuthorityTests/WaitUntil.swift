import Foundation
import Testing

/// Waits for a condition the daemon is expected to reach on its own — a filter
/// that finished arming, a presence that settled after its grace period.
///
/// One helper rather than one per suite, so the timeout and the failure message
/// are the same everywhere and a slow machine cannot make one suite flaky in a
/// way another is not.
func waitUntil(
    timeout: Duration = .seconds(5),
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @Sendable () async -> Bool
) async {
    let giveUpAt = ContinuousClock.now.advanced(by: timeout)
    while ContinuousClock.now < giveUpAt {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("Timed out", sourceLocation: sourceLocation)
}
