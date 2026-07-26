import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// The acceptance criterion "with the main window closed and a Commitment
/// active, the menu bar continues to show live remaining time (daemon-fed, not
/// app-state-fed)".
///
/// Both halves are tested here. **Live** is the countdown belonging to the
/// process rather than to a window's `.task`, so nothing stops when the last
/// window closes. **Daemon-fed** is the menu bar reading the same
/// ``ActiveCommitmentModel`` the window reads — the one object ``DaemonSession``
/// pushes status into — and re-projecting from it, never keeping a duration of
/// its own (ADR 0013, ui-spec §2 principle 6).
@MainActor
struct MenuBarLiveTimeTests {
    /// A clock that moves a minute every time it is read, and then stops.
    ///
    /// Stopping is what makes the countdown observable: a ticker running on a
    /// millisecond interval would race past any particular minute between two
    /// polls, so the clock is given a last instant to settle on and the test
    /// waits for the display to reach it.
    ///
    /// `nonisolated` is stated rather than inherited: the model reads it through
    /// a `@Sendable` clock closure, and the target's default isolation must not
    /// decide whether that compiles.
    private nonisolated final class SteppingClock: @unchecked Sendable {
        private let lock = NSLock()
        private var reads = 0

        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let step: TimeInterval
        let steps: Int

        init(step: TimeInterval = 60, steps: Int = .max) {
            self.step = step
            self.steps = steps
        }

        var readCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return reads
        }

        func now() -> Date {
            lock.lock()
            defer { lock.unlock() }
            let instant = start.addingTimeInterval(Double(min(reads, steps)) * step)
            reads += 1
            return instant
        }
    }

    private func model(
        clock: SteppingClock,
        expiryAutoReturn: Duration = .milliseconds(1)
    ) -> ActiveCommitmentModel {
        ActiveCommitmentModel(
            authority: StubCommitmentAuthorityClient(),
            collection: SampleCollection.emptyStore(),
            expiryAutoReturn: expiryAutoReturn,
            clock: { clock.now() }
        )
    }

    /// No window anywhere in this test: the model is handed a daemon status and
    /// told to count, exactly as the app scene does at start-up.
    @Test func theMenuBarKeepsCountingWithNoWindowOnScreen() async throws {
        // Two steps, so the clock settles two minutes past the last push and
        // the display settles with it.
        let clock = SteppingClock(steps: 2)
        let active = model(clock: clock)
        active.apply(
            SampleCollection.activeStatus(remaining: 90 * 60, observedAt: clock.start)
        )
        #expect(active.menuBar.statusBarText == "1:30")

        active.startCountdown(whileActive: .milliseconds(1))
        defer { active.stopCountdown() }

        try await pollUntil { active.menuBar.statusBarText == "1:28" }
    }

    /// One ticker for the process, however many times start-up asks for one.
    @Test func startingTheCountdownTwiceRunsOneTicker() async throws {
        let clock = SteppingClock()
        let active = model(clock: clock)
        active.apply(SampleCollection.activeStatus(observedAt: clock.start))
        let readsBefore = clock.readCount

        // A long interval, so each ticker reads the clock once and then sleeps:
        // a second ticker would show up as a second read.
        active.startCountdown(whileActive: .seconds(60))
        active.startCountdown(whileActive: .seconds(60))
        defer { active.stopCountdown() }

        try await pollUntil { clock.readCount > readsBefore }
        try await Task.sleep(for: .milliseconds(50))

        #expect(clock.readCount == readsBefore + 1)
    }

    /// The App Map's menu-bar row: expiry is *briefly* reflected, then the menu
    /// bar is back to Idle. "Briefly" cannot depend on somebody opening the
    /// window to press Done — with no window on screen there is nothing to
    /// press, and a menu bar still announcing a Commitment that ended hours ago
    /// would be the surface disagreeing with the product (App Map decision #7).
    @Test func theExpiryBeatEndsOnItsOwnWithNoWindowToDismissIt() async throws {
        let clock = SteppingClock(step: 0)
        let active = model(clock: clock)
        active.apply(
            DaemonStatus(
                observedAt: clock.start,
                commitment: .expired(endedAt: clock.start),
                readiness: SampleCollection.validatedReadiness(asOf: clock.start)
            )
        )
        #expect(active.isShowingExpiryAcknowledgment)

        try await pollUntil { !active.isShowingExpiryAcknowledgment }

        #expect(active.menuBar.glyph == .idle)
    }

    /// The menu bar renders what the daemon last said and nothing else. Before
    /// any status has arrived it does not claim a Mac is idle and ready — it
    /// says setup is unfinished, which is the only truthful thing to say about
    /// enforcement nobody has been told about (ui-spec §2 principle 2).
    @Test func theMenuBarSaysNothingAboutEnforcementItHasNotBeenTold() {
        let active = model(clock: SteppingClock())

        #expect(active.menuBar.glyph == .setup)
        #expect(active.menuBar.statusBarText == nil)
    }

    /// The one-truth rule, as an identity rather than a comparison of copy: the
    /// menu bar and the window's ribbon are derived from the same
    /// ``EnforcementStatus`` value on the same object, so they cannot disagree
    /// (ADR 0006, ui-spec §2 principle 6).
    @Test func theMenuBarAndTheWindowReadTheSameStatus() {
        let clock = SteppingClock()
        let active = model(clock: clock)
        active.apply(
            SampleCollection.activeStatus(
                health: .degraded,
                reason: .pathUnverified,
                observedAt: clock.start
            )
        )

        let ribbon = EnforcementRibbon.describing(active.status, asOf: active.now)

        #expect(active.menuBar.headline == ribbon.label)
        #expect(active.menuBar.detail == ribbon.detail)
        #expect(active.menuBar.degraded == active.degradedPresentation)
    }
}
