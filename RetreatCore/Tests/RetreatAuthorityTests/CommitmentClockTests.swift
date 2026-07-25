import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import RetreatAuthority

@Suite("The Commitment clock: duration accounting no clock change can shorten")
struct CommitmentClockTests {
    let activation = TimingFixture.activation

    @Test("Measured running time consumes remaining duration")
    func measuredRunningTimeIsConsumed() async throws {
        let monotonic = FakeMonotonicTimeSource()
        let wall = TestWallClock(activation)
        let authority = CommitmentAuthority(clock: wall.reader)
        let clock = CommitmentClock(
            authority: authority,
            monotonicTimeSource: monotonic,
            wallClock: wall.reader
        )

        _ = try await authority.activate(TimingFixture.request(hours: 1))
        await clock.tick()  // the first tick only takes a baseline reading

        monotonic.advance(by: 300)
        wall.advance(by: 300)
        await clock.tick()

        #expect(await authority.remainingDurationIfActive == 3600 - 300)
    }

    @Test("Running time measured before activation is never charged to the Commitment")
    func runningTimeBeforeActivationIsNotCharged() async throws {
        let monotonic = FakeMonotonicTimeSource()
        let wall = TestWallClock(activation)
        let authority = CommitmentAuthority(clock: wall.reader)
        let clock = CommitmentClock(
            authority: authority,
            monotonicTimeSource: monotonic,
            wallClock: wall.reader
        )

        // Ten minutes of the daemon simply running, with nothing committed.
        await clock.tick()
        monotonic.advance(by: 600)
        await clock.tick()

        _ = try await authority.activate(TimingFixture.request(hours: 1))

        // The window that straddles activation is not charged: only time the
        // clock measured with a Commitment already active may reduce the firm
        // number, and the leftover is given back in the strict direction.
        monotonic.advance(by: 120)
        await clock.tick()
        #expect(await authority.remainingDurationIfActive == 3600)

        monotonic.advance(by: 120)
        await clock.tick()
        #expect(await authority.remainingDurationIfActive == 3600 - 120)
    }

    @Test("Consumed duration is made durable on a cadence, not on every tick")
    func durabilityFollowsTheCheckpointCadence() async throws {
        let store = RecordingCheckpointStore()
        let wall = TestWallClock(activation)
        let monotonic = FakeMonotonicTimeSource()
        let authority = CommitmentAuthority(checkpointStore: store, clock: wall.reader)
        let clock = CommitmentClock(
            authority: authority,
            monotonicTimeSource: monotonic,
            wallClock: wall.reader,
            cadence: .init(checkpointInterval: 20, sleepGapThreshold: 10)
        )

        _ = try await authority.activate(TimingFixture.request(hours: 1))
        let writesForActivation = store.saved.count
        await clock.tick()

        // Three ordinary metronome windows: the firm number moves in memory, and
        // the file is left alone.
        for _ in 0..<3 {
            monotonic.advance(by: 5)
            await clock.tick()
        }
        #expect(await authority.remainingDurationIfActive == 3600 - 15)
        #expect(store.saved.count == writesForActivation)
        // What an abrupt power loss right now would resume from: more remaining
        // duration than was actually consumed, never less (ADR 0015).
        #expect(store.durableRemainingDuration == 3600)

        // Crossing the cadence writes once, and folds in everything consumed
        // since the last write.
        monotonic.advance(by: 5)
        await clock.tick()
        #expect(store.saved.count == writesForActivation + 1)
        #expect(store.durableRemainingDuration == 3600.0 - 20)

        // …and the next window starts the cadence over.
        monotonic.advance(by: 5)
        await clock.tick()
        #expect(store.saved.count == writesForActivation + 1)
        #expect(await authority.remainingDurationIfActive == 3600 - 25)
    }

    @Test("System sleep consumes remaining duration (story 42)")
    func systemSleepConsumesRemainingDuration() async throws {
        let monotonic = FakeMonotonicTimeSource()
        let wall = TestWallClock(activation)
        let authority = CommitmentAuthority(clock: wall.reader)
        let clock = CommitmentClock(
            authority: authority,
            monotonicTimeSource: monotonic,
            wallClock: wall.reader
        )

        _ = try await authority.activate(TimingFixture.request(hours: 8))
        await clock.tick()

        // The lid is shut for three hours. Closing the lid is not a pause: the
        // sleep-aware counter kept counting, and so did the Commitment.
        monotonic.advance(by: 3 * 3600)
        wall.advance(by: 3 * 3600)
        await clock.tick()

        #expect(await authority.remainingDurationIfActive == 5 * 3600)
    }

    @Test("Waking from sleep is written down at once and re-rendered for surfaces")
    func wakingFromSleepCheckpointsAndReRenders() async throws {
        let store = RecordingCheckpointStore()
        let monotonic = FakeMonotonicTimeSource()
        let wall = TestWallClock(activation)
        let authority = CommitmentAuthority(checkpointStore: store, clock: wall.reader)
        let clock = CommitmentClock(
            authority: authority,
            monotonicTimeSource: monotonic,
            wallClock: wall.reader,
            cadence: .init(checkpointInterval: 60, sleepGapThreshold: 10)
        )
        let log = StatusLog()
        _ = await authority.addStatusObserver { log.append($0) }

        _ = try await authority.activate(TimingFixture.request(hours: 8))
        await clock.tick()
        let announcementsBeforeSleep = log.statuses.count

        // A 45-second nap: less than the checkpoint cadence, but a sleeping Mac
        // is exactly where power runs out, so the consumed time is written down
        // immediately rather than carried in memory.
        monotonic.advance(by: 45)
        wall.advance(by: 45)
        await clock.tick()

        #expect(store.durableRemainingDuration == 8 * 3600.0 - 45)
        #expect(log.statuses.count == announcementsBeforeSleep + 1)
        #expect(log.statuses.last?.observedAt == wall.currentReading)
    }

    @Test("Powered-off time is not consumed: a counter that restarts is charged nothing (story 43)")
    func poweredOffTimeIsNotConsumed() async throws {
        let monotonic = FakeMonotonicTimeSource(secondsSinceOrigin: 40_000)
        let wall = TestWallClock(activation)
        let authority = CommitmentAuthority(clock: wall.reader)
        let clock = CommitmentClock(
            authority: authority,
            monotonicTimeSource: monotonic,
            wallClock: wall.reader
        )

        _ = try await authority.activate(TimingFixture.request(hours: 8))
        await clock.tick()
        monotonic.advance(by: 1800)
        wall.advance(by: 1800)
        await clock.tick()
        #expect(await authority.remainingDurationIfActive == 8 * 3600 - 1800)

        // The Mac is shut down for two days and booted again. The counter's
        // origin is the boot instant, so it now reads *less* than before — which
        // is evidence of a power cycle, never of elapsed time. Nothing is
        // charged, and the wall clock's two days are not consulted.
        monotonic.simulatePowerCycle(restartingAt: 5)
        wall.advance(by: 48 * 3600)
        await clock.tick()
        #expect(await authority.remainingDurationIfActive == 8 * 3600 - 1800)

        // Accounting resumes against the new origin, without back-charging the
        // gap.
        monotonic.advance(by: 600)
        wall.advance(by: 600)
        await clock.tick()
        #expect(await authority.remainingDurationIfActive == 8 * 3600 - 2400)
    }

    @Test("A wall-clock jump re-renders the projection and consumes nothing (story 44)")
    func wallClockJumpOnlyReRendersTheProjection() async throws {
        let monotonic = FakeMonotonicTimeSource()
        let wall = TestWallClock(activation)
        let authority = CommitmentAuthority(clock: wall.reader)
        let clock = CommitmentClock(
            authority: authority,
            monotonicTimeSource: monotonic,
            wallClock: wall.reader,
            cadence: .init(
                checkpointInterval: 600,
                sleepGapThreshold: 10,
                wallClockJumpTolerance: 2
            )
        )
        let log = StatusLog()
        _ = await authority.addStatusObserver { log.append($0) }

        _ = try await authority.activate(TimingFixture.request(hours: 8))
        await clock.tick()
        let announcements = log.statuses.count

        // A local administrator moves the clock five hours forward. One second of
        // running time was measured; one second is all that is consumed.
        monotonic.advance(by: 1)
        wall.advance(by: 1 + 5 * 3600)
        await clock.tick()
        #expect(await authority.remainingDurationIfActive == 8 * 3600 - 1)
        // Surfaces are told, because "Ends ~Fri 3:00 PM" now reads differently
        // even though the firm number did not move (story 46).
        #expect(log.statuses.count == announcements + 1)
        let afterJump = try #require(log.statuses.last)
        #expect(afterJump.observedAt == wall.currentReading)
        guard case .active(let projected) = afterJump.commitment else {
            Issue.record("Expected the Commitment to still be active")
            return
        }
        let oneSecondConsumed = wall.currentReading.addingTimeInterval(8 * 3600 - 1)
        #expect(projected.projectedEndTime.date == oneSecondConsumed)

        // And backwards — a rollback attempt is just another re-render.
        monotonic.advance(by: 1)
        wall.jump(to: activation.addingTimeInterval(-9 * 3600))
        await clock.tick()
        #expect(await authority.remainingDurationIfActive == 8 * 3600 - 2)
        #expect(log.statuses.count == announcements + 2)
    }

    @Test("Consuming the last of the duration expires the Commitment at once (story 41)")
    func consumingTheDurationExpiresTheCommitment() async throws {
        let store = RecordingCheckpointStore()
        let monotonic = FakeMonotonicTimeSource()
        let wall = TestWallClock(activation)
        let authority = CommitmentAuthority(checkpointStore: store, clock: wall.reader)
        let clock = CommitmentClock(
            authority: authority,
            monotonicTimeSource: monotonic,
            wallClock: wall.reader,
            // A cadence no window in this test reaches, so expiry has to land
            // durably on its own account rather than by luck of the cadence.
            cadence: .init(
                checkpointInterval: 600,
                sleepGapThreshold: 100,
                wallClockJumpTolerance: 2
            )
        )
        let log = StatusLog()
        _ = await authority.addStatusObserver { log.append($0) }

        _ = try await authority.activate(TimingFixture.request(seconds: 5))
        await clock.tick()
        let writesBefore = store.saved.count

        monotonic.advance(by: 3)
        wall.advance(by: 3)
        await clock.tick()
        #expect(await authority.remainingDurationIfActive == 2)
        #expect(store.saved.count == writesBefore)

        monotonic.advance(by: 3)
        wall.advance(by: 3)
        await clock.tick()

        // Expiry is a change of kind, not a smaller number: it is written down
        // and announced immediately, whatever the checkpoint cadence says.
        #expect(await authority.status().commitment == .expired(endedAt: wall.currentReading))
        #expect(store.saved.count == writesBefore + 1)
        #expect(store.saved.last?.state == .expired(endedAt: wall.currentReading))
        #expect(log.statuses.last?.commitment == .expired(endedAt: wall.currentReading))
    }

    @Test("A restart resumes from the checkpoint, not from a wall-clock delta (story 45)")
    func restartResumesFromTheCheckpoint() async throws {
        let store = RecordingCheckpointStore()
        let monotonic = FakeMonotonicTimeSource()
        let wall = TestWallClock(activation)
        let authority = CommitmentAuthority(checkpointStore: store, clock: wall.reader)
        let clock = CommitmentClock(
            authority: authority,
            monotonicTimeSource: monotonic,
            wallClock: wall.reader
        )

        _ = try await authority.activate(TimingFixture.request(hours: 8))
        await clock.tick()
        monotonic.advance(by: 30)
        wall.advance(by: 30)
        await clock.tick()
        monotonic.advance(by: 30)
        wall.advance(by: 30)
        await clock.tick()
        #expect(store.durableRemainingDuration == 8 * 3600.0 - 60)
        let projectionBeforeShutdown = try #require(
            await authority.status().commitment.activeProjectedEndTime
        )

        // The Mac is shut down. It comes back twenty hours later — and whoever
        // shut it down also set the clock forward, so the wall clock now insists
        // the Commitment ended twelve hours ago.
        let restartedMonotonic = FakeMonotonicTimeSource(secondsSinceOrigin: 4)
        let restartedWall = TestWallClock(activation.addingTimeInterval(20 * 3600))
        let restarted = CommitmentAuthority(checkpointStore: store, clock: restartedWall.reader)
        let restartedClock = CommitmentClock(
            authority: restarted,
            monotonicTimeSource: restartedMonotonic,
            wallClock: restartedWall.reader
        )

        // Resumed from the last durable checkpoint. The wall clock's claim is not
        // consulted, so it cannot advance expiry.
        #expect(await restarted.remainingDurationIfActive == 8 * 3600.0 - 60)

        // The End Time is a projection, so it simply moves later: the hours the
        // Mac spent powered off were never consumed (story 46).
        let projectionAfterRestart = try #require(
            await restarted.status().commitment.activeProjectedEndTime
        )
        let projectedFromResumedDuration =
            restartedWall.currentReading.addingTimeInterval(8 * 3600 - 60)
        #expect(projectionAfterRestart.date == projectedFromResumedDuration)
        #expect(projectionAfterRestart > projectionBeforeShutdown)

        // And accounting picks up against the new counter origin, charging only
        // what it measures from here.
        await restartedClock.tick()
        restartedMonotonic.advance(by: 120)
        restartedWall.advance(by: 120)
        await restartedClock.tick()
        #expect(await restarted.remainingDurationIfActive == 8 * 3600.0 - 180)
    }

    @Test("The metronome consumes duration on its own, and stops when it is told to")
    func theMetronomeRunsAndStops() async throws {
        // Each reading of the counter gains a second, so a few milliseconds of
        // real test time stand in for a few seconds of running time.
        let monotonic = FakeMonotonicTimeSource(advancingPerReadBy: 1)
        let wall = TestWallClock(activation)
        let authority = CommitmentAuthority(clock: wall.reader)
        let clock = CommitmentClock(
            authority: authority,
            monotonicTimeSource: monotonic,
            wallClock: wall.reader,
            cadence: .init(tick: .milliseconds(5))
        )

        _ = try await authority.activate(TimingFixture.request(hours: 1))
        await clock.start()

        // Nothing in the test drives the clock: the daemon's own metronome does.
        let giveUpAt = ContinuousClock.now.advanced(by: .seconds(5))
        while await authority.remainingDurationIfActive == 3600, ContinuousClock.now < giveUpAt {
            try await Task.sleep(for: .milliseconds(5))
        }
        let consumed = try #require(await authority.remainingDurationIfActive)
        #expect(consumed < 3600)

        await clock.stop()
        // A stopped clock consumes nothing more — the daemon must be able to shut
        // down its metronome without the Commitment's number drifting afterwards.
        let frozen = try #require(await authority.remainingDurationIfActive)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await authority.remainingDurationIfActive == frozen)
    }

    @Test("Restarting the metronome does not back-charge the time it was stopped")
    func restartingTheMetronomeDoesNotBackChargeStoppedTime() async throws {
        let monotonic = FakeMonotonicTimeSource()
        let wall = TestWallClock(activation)
        let authority = CommitmentAuthority(clock: wall.reader)
        let clock = CommitmentClock(
            authority: authority,
            monotonicTimeSource: monotonic,
            wallClock: wall.reader,
            cadence: .init(tick: .seconds(3600))
        )

        _ = try await authority.activate(TimingFixture.request(hours: 8))
        await clock.start()
        await clock.tick()
        monotonic.advance(by: 60)
        wall.advance(by: 60)
        await clock.tick()
        #expect(await authority.remainingDurationIfActive == 8 * 3600 - 60)

        await clock.stop()
        // An hour passes with nothing measuring it, then the metronome starts
        // again. Only windows the clock actually measured are charged, so the
        // unmeasured hour is given back rather than back-charged.
        monotonic.advance(by: 3600)
        wall.advance(by: 3600)
        await clock.start()
        await clock.tick()
        #expect(await authority.remainingDurationIfActive == 8 * 3600 - 60)

        monotonic.advance(by: 60)
        wall.advance(by: 60)
        await clock.tick()
        #expect(await authority.remainingDurationIfActive == 8 * 3600 - 120)
        await clock.stop()
    }

    @Test(
        "Clock and time-zone notifications only re-render the projection",
        arguments: [ProjectionInvalidation.systemClockChanged, .timeZoneChanged]
    )
    func systemTimeNotificationsOnlyReRender(_ event: ProjectionInvalidation) async throws {
        let monotonic = FakeMonotonicTimeSource()
        let wall = TestWallClock(activation)
        let events = TestProjectionInvalidationSource()
        let authority = CommitmentAuthority(clock: wall.reader)
        let clock = CommitmentClock(
            authority: authority,
            monotonicTimeSource: monotonic,
            wallClock: wall.reader,
            // A tick interval no test run will reach, so the only thing that can
            // produce a status here is the notification.
            cadence: .init(tick: .seconds(3600)),
            projectionInvalidations: events
        )
        let log = StatusLog()
        _ = await authority.addStatusObserver { log.append($0) }

        _ = try await authority.activate(TimingFixture.request(hours: 8))
        await clock.start()
        defer { Task { await clock.stop() } }
        let announcements = log.statuses.count

        // The clock is set, or the Mac moves to another time zone. Either way the
        // calendar between now and the End Time changed, and the firm number did
        // not.
        wall.advance(by: 5 * 3600)
        events.send(event)

        let giveUpAt = ContinuousClock.now.advanced(by: .seconds(5))
        while log.statuses.count == announcements, ContinuousClock.now < giveUpAt {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(log.statuses.count == announcements + 1)
        #expect(await authority.remainingDurationIfActive == 8 * 3600)
        let reRendered = try #require(log.statuses.last?.commitment.activeProjectedEndTime)
        #expect(reRendered.date == wall.currentReading.addingTimeInterval(8 * 3600))
    }

    @Test("A wall clock that lies on every reading cannot move the firm number")
    func aLyingWallClockCannotChangeRemainingDuration() async throws {
        let monotonic = FakeMonotonicTimeSource()
        // The wall clock injected into the engine is one that intentionally lies:
        // successive readings land a week ahead, a month behind, three weeks
        // ahead. Any path that derived remaining duration from it would produce
        // nonsense instead of the exact measured total asserted below.
        let liar = LyingWallClock(anchoredAt: activation)
        let store = RecordingCheckpointStore()
        let authority = CommitmentAuthority(checkpointStore: store, clock: liar.reader)
        let clock = CommitmentClock(
            authority: authority,
            monotonicTimeSource: monotonic,
            wallClock: liar.reader,
            cadence: .init(checkpointInterval: 30, sleepGapThreshold: 10)
        )

        _ = try await authority.activate(TimingFixture.request(hours: 8))
        await clock.tick()
        for _ in 0..<12 {
            monotonic.advance(by: 10)
            await clock.tick()
        }
        #expect(await authority.remainingDurationIfActive == 8 * 3600.0 - 120)

        // Neither does anything else the daemon does while the clock lies:
        // strengthening the Scope, re-rendering the projection, recording
        // Degraded.
        _ = try await authority.strengthen(.websites([TimingFixture.domain("x.com")]))
        _ = await authority.reprojectEndTime()
        _ = try await authority.recordHealth(.degraded)
        #expect(await authority.remainingDurationIfActive == 8 * 3600.0 - 120)

        // And a restart under the same lying clock resumes from what was written
        // down, which is never less than the measured truth.
        let restarted = CommitmentAuthority(checkpointStore: store, clock: liar.reader)
        let resumed = try #require(await restarted.remainingDurationIfActive)
        #expect(resumed >= 8 * 3600.0 - 120)
        #expect(resumed <= 8 * 3600.0)
    }

    @Test("Extending can only lengthen a Commitment, whatever the wall clock reads")
    func extensionCannotShortenUnderAJumpedClock() async throws {
        let wall = TestWallClock(activation)
        let authority = CommitmentAuthority(clock: wall.reader)

        _ = try await authority.activate(TimingFixture.request(hours: 2))

        // The clock is set five hours forward. A client's own reading of the same
        // system clock is equally wrong, so the End Time it proposes is measured
        // against the same instant the daemon projects from — and the arithmetic
        // can only add.
        wall.advance(by: 5 * 3600)
        _ = try await authority.extend(
            to: ProjectedEndTime(date: wall.currentReading.addingTimeInterval(3 * 3600))
        )
        #expect(await authority.remainingDurationIfActive == 3 * 3600.0)

        // An End Time that is not later is refused rather than applied, so
        // "extend" can never be used as "shorten" (story 32, ADR 0004).
        await #expect(throws: DaemonError.self) {
            _ = try await authority.extend(
                to: ProjectedEndTime(date: wall.currentReading.addingTimeInterval(600))
            )
        }
        #expect(await authority.remainingDurationIfActive == 3 * 3600.0)
    }

    @Test("The system source reports the notifications macOS posts when the clock is set")
    func systemSourceReportsClockAndTimeZoneNotifications() async throws {
        let source = SystemProjectionInvalidationSource()
        var events = source.invalidations().makeAsyncIterator()

        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        #expect(await events.next() == .systemClockChanged)

        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        #expect(await events.next() == .timeZoneChanged)
    }
}

extension CommitmentStatus {
    /// The projected End Time of an active Commitment, for tests that compare
    /// projections across restarts.
    var activeProjectedEndTime: ProjectedEndTime? {
        guard case .active(let commitment) = self else { return nil }
        return commitment.projectedEndTime
    }
}
