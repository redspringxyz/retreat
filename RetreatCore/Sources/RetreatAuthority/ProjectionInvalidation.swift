import Foundation

/// A system event that changes how the End Time *reads*, and nothing else.
///
/// End Time is a projection of remaining duration onto the calendar (ADR 0015).
/// When the calendar itself is redefined underneath it — the clock is set, the
/// Mac moves to another time zone — the projection has to be recomputed and
/// surfaces told, so status stays truthful (story 46). None of these events is
/// evidence that any running time passed, so none of them can reduce remaining
/// duration: they reach exactly one method,
/// ``CommitmentAuthority/reprojectEndTime()``, which has no way to change it.
public enum ProjectionInvalidation: Hashable, Sendable {
    /// The wall clock was set — System Settings, `date`, an NTP correction, or a
    /// deliberate attempt to move a Commitment's End Time.
    case systemClockChanged

    /// The system time zone changed.
    case timeZoneChanged

    // Waking from sleep is deliberately *not* a case here. A root launch daemon
    // has no session to take `NSWorkspace` wake notifications from, and it does
    // not need one: waking is visible in the counter itself, as a gap between two
    // samples far larger than the tick interval, and ``CommitmentClock`` treats
    // that gap as both the time to consume and the moment to re-render. The
    // evidence is the measurement rather than a notification that could be missed.
}

/// Where ``CommitmentClock`` learns that a projection needs re-rendering.
///
/// A protocol so the timing engine can be driven by a test instead of by macOS.
public protocol ProjectionInvalidationSource: Sendable {
    func invalidations() -> AsyncStream<ProjectionInvalidation>
}

/// The macOS notifications that mean "the calendar moved": `NSSystemClockDidChange`
/// and `NSSystemTimeZoneDidChange`.
///
/// This is the *prompt* path, not the guarantee. Notification delivery in a
/// launch daemon depends on what is servicing the process's run loop, so
/// ``CommitmentClock`` also notices a set clock directly, by comparing each
/// window's wall-clock movement against the running time it measured. Losing a
/// notification therefore costs at most one tick of promptness and can never
/// cost correctness — and neither path can touch remaining duration.
public struct SystemProjectionInvalidationSource: ProjectionInvalidationSource {
    /// Carries the opaque observer tokens to the stream's termination handler.
    /// They are only ever handed straight back to `NotificationCenter`.
    private final class Observers: @unchecked Sendable {
        let center: NotificationCenter
        let tokens: [any NSObjectProtocol]

        init(center: NotificationCenter, tokens: [any NSObjectProtocol]) {
            self.center = center
            self.tokens = tokens
        }

        func stopObserving() {
            for token in tokens { center.removeObserver(token) }
        }
    }

    private let center: NotificationCenter

    public init(center: NotificationCenter = .default) {
        self.center = center
    }

    public func invalidations() -> AsyncStream<ProjectionInvalidation> {
        AsyncStream { continuation in
            let observed: [(Notification.Name, ProjectionInvalidation)] = [
                (.NSSystemClockDidChange, .systemClockChanged),
                (.NSSystemTimeZoneDidChange, .timeZoneChanged),
            ]
            let observers = Observers(
                center: center,
                tokens: observed.map { name, event in
                    center.addObserver(forName: name, object: nil, queue: nil) { _ in
                        continuation.yield(event)
                    }
                }
            )
            continuation.onTermination = { _ in observers.stopObserving() }
        }
    }
}
