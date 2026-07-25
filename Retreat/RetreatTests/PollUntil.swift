import Foundation
import Testing

/// Waits for a condition the app is expected to reach on its own — a status
/// pushed over a subscription, a session that reconnected.
///
/// One helper rather than one per suite, so the timeout and the failure message
/// are the same everywhere and a slow machine cannot make one suite flaky in a
/// way another is not.
/// Counted in *attempts* rather than against the wall clock on purpose. These
/// suites are `@MainActor` and run alongside each other, so the main actor can
/// be busy for long enough to blow a wall-clock budget while the condition was
/// only ever a hop away. A count yields the same number of chances however
/// loaded the machine is.
@MainActor
func pollUntil(
    _ condition: @MainActor () -> Bool,
    attempts: Int = 400,
    sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    for _ in 0..<attempts {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("condition never became true", sourceLocation: sourceLocation)
}
