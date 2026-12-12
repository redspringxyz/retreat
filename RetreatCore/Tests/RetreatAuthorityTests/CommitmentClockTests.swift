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
        let harness = await TimingHarness()

        _ = try await harness.authority.activateForTesting(TimingFixture.request(hours: 1))
        await harness.clock.tick()  // the first tick only takes a baseline reading

        harness.passTime(300)
        await harness.clock.tick()

        #expect(await harness.remainingDurationIfActive == 3600 - 300)
    }

    @Test("Running time measured before activation is never charged to the Commitment")
    func runningTimeBeforeActivationIsNotCharged() async throws {
        let harness = await TimingHarness()

        // Ten minutes of the daemon simply running, with nothing committed.
        await harness.clock.tick()
        harness.passTime(600)
        await harness.clock.tick()

        _ = try await harness.authority.activateForTesting(TimingFixture.request(hours: 1))

        // The window starts at activation, including time before the first tick.
        harness.passTime(120)
        await harness.clock.tick()
        #expect(await harness.remainingDurationIfActive == 3600 - 120)

        harness.passTime(120)
        await harness.clock.tick()
        #expect(await harness.remainingDurationIfActive == 3600 - 240)
    }

    @Test("Consumed duration is made durable on a cadence, not on every tick")
    func durabilityFollowsTheCheckpointCadence() async throws {
        let harness = await TimingHarness(
            cadence: .init(checkpointInterval: 20, sleepGapThreshold: 10)
        )

        _ = try await harness.authority.activateForTesting(TimingFixture.request(hours: 1))
        let writesForActivation = harness.store.saved.count
        await harness.clock.tick()

        // Three ordinary metronome windows: the firm number moves in memory, and
        // the file is left alone.
        for _ in 0..<3 {
            harness.passTime(5)
            await harness.clock.tick()
        }
        #expect(await harness.remainingDurationIfActive == 3600 - 15)
        #expect(harness.store.saved.count == writesForActivation)
        // What an abrupt power loss right now would resume from: more remaining
        // duration than was actually consumed, never less (ADR 0015).
        #expect(harness.store.durableRemainingDuration == 3600)

        // Crossing the cadence writes once, and folds in everything consumed
        // since the last write.
        harness.passTime(5)
        await harness.clock.tick()
        #expect(harness.store.saved.count == writesForActivation + 1)
        #expect(harness.store.durableRemainingDuration == 3600.0 - 20)

        // …and the next window starts the cadence over.
        harness.passTime(5)
        await harness.clock.tick()
        #expect(harness.store.saved.count == writesForActivation + 1)
        #expect(await harness.remainingDurationIfActive == 3600 - 25)
    }

    @Test("System sleep consumes remaining duration (story 42)")
    func systemSleepConsumesRemainingDuration() async throws {
        let harness = await TimingHarness()

        _ = try await harness.authority.activateForTesting(TimingFixture.request(hours: 8))
        await harness.clock.tick()

        // The lid is shut for three hours. Closing the lid is not a pause: the
        // sleep-aware counter kept counting, and so did the Commitment.
        harness.passTime(3 * 3600)
        await harness.clock.tick()

        #expect(await harness.remainingDurationIfActive == 5 * 3600)
    }

    @Test("Waking from sleep is written down at once and re-rendered for surfaces")
    func wakingFromSleepCheckpointsAndReRenders() async throws {
        let harness = await TimingHarness(
            cadence: .init(checkpointInterval: 60, sleepGapThreshold: 10)
        )

        _ = try await harness.authority.activateForTesting(TimingFixture.request(hours: 8))
        await harness.clock.tick()
        let announcementsBeforeSleep = harness.log.statuses.count

        // A 45-second nap: less than the checkpoint cadence, but a sleeping Mac
        // is exactly where power runs out, so the consumed time is written down
        // immediately rather than carried in memory.
        harness.passTime(45)
        await harness.clock.tick()

        #expect(harness.store.durableRemainingDuration == 8 * 3600.0 - 45)
        #expect(harness.log.statuses.count == announcementsBeforeSleep + 1)
        #expect(harness.log.statuses.last?.observedAt == harness.wall.currentReading)
    }

    @Test("Powered-off time is not consumed: a counter that restarts is charged nothing (story 43)")
    func poweredOffTimeIsNotConsumed() async throws {
        let harness = await TimingHarness(
            monotonic: FakeMonotonicTimeSource(secondsSinceOrigin: 40_000)
        )

        _ = try await harness.authority.activateForTesting(TimingFixture.request(hours: 8))
        await harness.clock.tick()
        harness.passTime(1800)
        await harness.clock.tick()
        #expect(await harness.remainingDurationIfActive == 8 * 3600 - 1800)

        // The Mac is shut down for two days and booted again. The counter's
        // origin is the boot instant, so it now reads *less* than before — which
        // is evidence of a power cycle, never of elapsed time. Nothing is
        // charged, and the wall clock's two days are not consulted.
        harness.monotonic.simulatePowerCycle(restartingAt: 5)
        harness.wall.advance(by: 48 * 3600)
        await harness.clock.tick()
        #expect(await harness.remainingDurationIfActive == 8 * 3600 - 1800)

        // Accounting resumes against the new origin, without back-charging the
        // gap.
        harness.passTime(600)
        await harness.clock.tick()
        #expect(await harness.remainingDurationIfActive == 8 * 3600 - 2400)
    }

    @Test("A shutdown gap moves the projection later and says so (story 46)")
    func poweredOffGapReRendersTheProjection() async throws {
        let harness = await TimingHarness(
            monotonic: FakeMonotonicTimeSource(secondsSinceOrigin: 40_000)
        )

        _ = try await harness.authority.activateForTesting(TimingFixture.request(hours: 8))
        await harness.clock.tick()
        harness.passTime(1800)
        await harness.clock.tick()
        let announcements = harness.log.statuses.count
        let projectionBefore = try #require(
            harness.log.statuses.last?.commitment.activeProjectedEndTime
        )

        // Two days powered off. The counter restarted, so nothing is consumed —
        // but the End Time is remaining duration laid onto the calendar from
        // *now*, and now is two days later. Surfaces are told, because the
        // rendering changed even though the firm number did not.
        harness.monotonic.simulatePowerCycle(restartingAt: 5)
        harness.wall.advance(by: 48 * 3600)
        await harness.clock.tick()

        #expect(await harness.remainingDurationIfActive == 8 * 3600 - 1800)
        #expect(harness.log.statuses.count == announcements + 1)
        let reRendered = try #require(
            harness.log.statuses.last?.commitment.activeProjectedEndTime
        )
        #expect(reRendered.date == harness.wall.currentReading.addingTimeInterval(8 * 3600 - 1800))
        #expect(reRendered > projectionBefore)
    }

    @Test("A wall-clock jump re-renders the projection and consumes nothing (story 44)")
    func wallClockJumpOnlyReRendersTheProjection() async throws {
        let harness = await TimingHarness(
            cadence: .init(
                checkpointInterval: 600,
                sleepGapThreshold: 10,
                wallClockJumpTolerance: 2
            )
        )

        _ = try await harness.authority.activateForTesting(TimingFixture.request(hours: 8))
        await harness.clock.tick()
        let announcements = harness.log.statuses.count

        // A local administrator moves the clock five hours forward. One second of
        // running time was measured; one second is all that is consumed.
        harness.monotonic.advance(by: 1)
        harness.wall.advance(by: 1 + 5 * 3600)
        await harness.clock.tick()
        #expect(await harness.remainingDurationIfActive == 8 * 3600 - 1)
        // Surfaces are told, because "Ends ~Fri 3:00 PM" now reads differently
        // even though the firm number did not move (story 46).
        #expect(harness.log.statuses.count == announcements + 1)
        let afterJump = try #require(harness.log.statuses.last)
        #expect(afterJump.observedAt == harness.wall.currentReading)
        guard case .active(let projected) = afterJump.commitment else {
            Issue.record("Expected the Commitment to still be active")
            return
        }
        let oneSecondConsumed = harness.wall.currentReading.addingTimeInterval(8 * 3600 - 1)
        #expect(projected.projectedEndTime.date == oneSecondConsumed)

        // And backwards — a rollback attempt is just another re-render.
        harness.monotonic.advance(by: 1)
        harness.wall.jump(to: activation.addingTimeInterval(-9 * 3600))
        await harness.clock.tick()
        #expect(await harness.remainingDurationIfActive == 8 * 3600 - 2)
        #expect(harness.log.statuses.count == announcements + 2)
    }

    @Test("Consuming the last of the duration expires the Commitment at once (story 41)")
    func consumingTheDurationExpiresTheCommitment() async throws {
        let harness = await TimingHarness(
            // A cadence no window in this test reaches, so expiry has to land
            // durably on its own account rather than by luck of the cadence.
            cadence: .init(
                checkpointInterval: 600,
                sleepGapThreshold: 100,
                wallClockJumpTolerance: 2
            )
        )

        _ = try await harness.authority.activateForTesting(TimingFixture.request(seconds: 5))
        await harness.clock.tick()
        let writesBefore = harness.store.saved.count

        harness.passTime(3)
        await harness.clock.tick()
        #expect(await harness.remainingDurationIfActive == 2)
        #expect(harness.store.saved.count == writesBefore)

        harness.passTime(3)
        await harness.clock.tick()

        // Expiry is a change of kind, not a smaller number: it is written down
        // and announced immediately, whatever the checkpoint cadence says.
        let endedAt = harness.wall.currentReading
        #expect(await harness.authority.status().commitment == .expired(endedAt: endedAt))
        #expect(harness.store.saved.count == writesBefore + 1)
        #expect(harness.store.saved.last?.state == .expired(endedAt: endedAt))
        #expect(harness.log.statuses.last?.commitment == .expired(endedAt: endedAt))
    }

    @Test("A restart resumes from the checkpoint, not from a wall-clock delta (story 45)")
    func restartResumesFromTheCheckpoint() async throws {
        let harness = await TimingHarness()

        _ = try await harness.authority.activateForTesting(TimingFixture.request(hours: 8))
        await harness.clock.tick()
        harness.passTime(30)
        await harness.clock.tick()
        harness.passTime(30)
        await harness.clock.tick()
        #expect(harness.store.durableRemainingDuration == 8 * 3600.0 - 60)
        let projectionBeforeShutdown = try #require(
            await harness.authority.status().commitment.activeProjectedEndTime
        )

        // The Mac is shut down. It comes back twenty hours later — and whoever
        // shut it down also set the clock forward, so the wall clock now insists
        // the Commitment ended twelve hours ago.
        let restartedMonotonic = FakeMonotonicTimeSource(secondsSinceOrigin: 4)
        let restartedWall = TestWallClock(activation.addingTimeInterval(20 * 3600))
        let restarted = CommitmentAuthority(
            durableState: DurableCommitmentStore(
                current: harness.store, lastKnownGood: InMemoryCommitmentCheckpointStore()),
            clock: restartedWall.reader, monotonicTimeSource: restartedMonotonic
        )
        let restartedClock = CommitmentClock(
            authority: restarted,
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
        let harness = await TimingHarness(
            cadence: .init(tickInterval: .milliseconds(5), checkpointInterval: 1)
        )

        _ = try await harness.authority.activateForTesting(TimingFixture.request(hours: 1))
        await harness.clock.start()

        harness.passTime(1)
        await waitUntil { harness.store.durableRemainingDuration == 3599 }
        #expect(harness.store.durableRemainingDuration == 3599)

        await harness.clock.stop()
        harness.passTime(1)
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.store.durableRemainingDuration == 3599)
    }

    @Test("A scheduler restart still charges time since activation")
    func restartingSchedulerAccountsForStoppedTime() async throws {
        let harness = await TimingHarness(cadence: .init(tickInterval: .seconds(3600)))

        _ = try await harness.authority.activateForTesting(TimingFixture.request(hours: 8))
        await harness.clock.start()
        await harness.clock.tick()
        harness.passTime(60)
        await harness.clock.tick()
        #expect(await harness.remainingDurationIfActive == 8 * 3600 - 60)

        await harness.clock.stop()
        // No scheduler was running, but the continuous counter kept advancing.
        harness.passTime(3600)
        await harness.clock.start()
        await harness.clock.tick()
        #expect(await harness.remainingDurationIfActive == 7 * 3600 - 60)

        harness.passTime(60)
        await harness.clock.tick()
        #expect(await harness.remainingDurationIfActive == 7 * 3600 - 120)
        await harness.clock.stop()
    }

    @Test(
        "Clock and time-zone notifications only re-render the projection",
        arguments: [ProjectionInvalidation.systemClockChanged, .timeZoneChanged]
    )
    func systemTimeNotificationsOnlyReRender(_ event: ProjectionInvalidation) async throws {
        let events = TestProjectionInvalidationSource()
        let harness = await TimingHarness(
            // A tick interval no test run will reach, so the only thing that can
            // produce a status here is the notification.
            cadence: .init(tickInterval: .seconds(3600)),
            projectionInvalidations: events
        )

        _ = try await harness.authority.activateForTesting(TimingFixture.request(hours: 8))
        await harness.clock.start()
        defer { Task { await harness.clock.stop() } }
        let announcements = harness.log.statuses.count

        // The clock is set, or the Mac moves to another time zone. Either way the
        // calendar between now and the End Time changed, and the firm number did
        // not. (A real time-zone change moves how a `Date` *renders* rather than
        // what it reads; moving the test clock stands in for both, because the
        // engine's only permitted response to either is the same re-render.)
        harness.wall.advance(by: 5 * 3600)
        events.send(event)

        let giveUpAt = ContinuousClock.now.advanced(by: .seconds(5))
        while harness.log.statuses.count == announcements, ContinuousClock.now < giveUpAt {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(harness.log.statuses.count == announcements + 1)
        #expect(await harness.remainingDurationIfActive == 8 * 3600)
        let reRendered = try #require(harness.log.statuses.last?.commitment.activeProjectedEndTime)
        #expect(reRendered.date == harness.wall.currentReading.addingTimeInterval(8 * 3600))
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
        let authority = CommitmentAuthority(
            durableState: DurableCommitmentStore(
                current: store, lastKnownGood: InMemoryCommitmentCheckpointStore()),
            clock: liar.reader, monotonicTimeSource: monotonic
        )
        let clock = CommitmentClock(
            authority: authority,
            wallClock: liar.reader,
            cadence: .init(checkpointInterval: 30, sleepGapThreshold: 10),
            projectionInvalidations: TestProjectionInvalidationSource()
        )

        _ = try await authority.activateForTesting(TimingFixture.request(hours: 8))
        liar.startJumping()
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
        _ = await authority.recordEnforcementHealth(.degraded(.recoveringFromCorruption))
        #expect(await authority.remainingDurationIfActive == 8 * 3600.0 - 120)

        // And a restart under the same lying clock resumes from what was written
        // down, which is never less than the measured truth.
        let restarted = CommitmentAuthority(
            durableState: DurableCommitmentStore(
                current: store, lastKnownGood: InMemoryCommitmentCheckpointStore()),
            clock: liar.reader, monotonicTimeSource: monotonic
        )
        let resumed = try #require(await restarted.remainingDurationIfActive)
        #expect(resumed >= 8 * 3600.0 - 120)
        #expect(resumed <= 8 * 3600.0)
    }

    @Test("Extending can only lengthen a Commitment, whatever the wall clock reads")
    func extensionCannotShortenUnderAJumpedClock() async throws {
        let wall = TestWallClock(activation)
        let authority = CommitmentAuthority(
            clock: wall.reader, monotonicTimeSource: FakeMonotonicTimeSource())

        _ = try await authority.activateForTesting(TimingFixture.request(hours: 2))

        // Extending is the one verb that reads a calendar instant at all, so it is
        // the one worth pointing a set clock at. The clock is moved five hours
        // forward. A client's own reading of the same system clock is equally
        // wrong, so the End Time it proposes is measured against the same instant
        // the daemon projects from — and the arithmetic can only add.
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

        // And rolled *backwards*, which is the direction an attacker wants: the
        // proposal is still compared against the projection from the same instant,
        // so a rolled-back clock buys nothing and shortens nothing.
        wall.jump(to: activation.addingTimeInterval(-30 * 3600))
        await #expect(throws: DaemonError.self) {
            _ = try await authority.extend(
                to: ProjectedEndTime(date: wall.currentReading.addingTimeInterval(60))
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

    @Test("The production counter is the sleep-inclusive one, reported in seconds")
    func productionSourceIsTheSleepInclusiveCounter() async throws {
        let source = ContinuousMonotonicTimeSource()

        // Every other test here drives a fake, which is the only way to assert
        // "eight hours of sleep consumed eight hours" in a suite that runs in
        // milliseconds — but it leaves the production primitive itself untested.
        // This pins it. On Darwin `CLOCK_MONOTONIC_RAW` is the counter that keeps
        // running through system sleep and `mach_continuous_time()` is the same
        // counter, so this equality is the contract ADR 0015 and story 42 need.
        var sleepInclusive = timespec()
        #expect(clock_gettime(CLOCK_MONOTONIC_RAW, &sleepInclusive) == 0)
        let expected = Double(sleepInclusive.tv_sec) + Double(sleepInclusive.tv_nsec) / 1e9
        #expect(abs(source.secondsSinceOrigin - expected) < 1)

        // Which also proves the timebase conversion produces *seconds*: raw Mach
        // ticks or nanoseconds would be off by orders of magnitude here, and a
        // counter reading in nanoseconds would consume a 24-hour Commitment in a
        // single tick.
        //
        // Swapping in `mach_absolute_time()` / `CLOCK_UPTIME_RAW` — the awake-only
        // counter — fails the equality above on any Mac that has slept since boot,
        // which is the mistake story 42 exists to forbid. The two agree on a
        // machine that has never slept, so this reading is asserted as a floor
        // rather than an equality.
        var awakeOnly = timespec()
        #expect(clock_gettime(CLOCK_UPTIME_RAW, &awakeOnly) == 0)
        #expect(source.secondsSinceOrigin >= Double(awakeOnly.tv_sec))

        // And it only ever moves forward.
        let first = source.secondsSinceOrigin
        let second = source.secondsSinceOrigin
        #expect(second >= first)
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

extension CommitmentClockTests {
    @Test("Sleeping immediately after activation expires before the first active sample")
    func sleepBeforeFirstTick() async throws {
        let harness = await TimingHarness()
        await harness.clock.tick()
        harness.passTime(300)
        _ = try await harness.authority.activateForTesting(TimingFixture.request(hours: 1))
        harness.passTime(7200)
        await harness.clock.tick()
        #expect(
            harness.log.statuses.last?.commitment == .expired(endedAt: harness.wall.currentReading))
        #expect(harness.store.saved.last?.state == .expired(endedAt: harness.wall.currentReading))
    }

    @Test("The same boot consumes daemon downtime while a later boot preserves remaining time")
    func restartAccounting() async throws {
        let store = DurableCommitmentStore.inMemory()
        let source = FakeMonotonicTimeSource()
        func daemon(_ boot: String) -> CommitmentAuthority {
            CommitmentAuthority(durableState: store, monotonicTimeSource: source, bootID: boot)
        }
        let first = daemon("first")
        let accepted = try await first.activateForTesting(TimingFixture.request(hours: 1))
        source.advance(by: 600)
        let restarted = daemon("first")
        guard case .active(let after) = await restarted.status().commitment,
            case .active(let before) = accepted.commitment
        else {
            Issue.record("Expected the same active Commitment")
            return
        }
        #expect(after.remainingDuration == 3000)
        #expect(after.expiryContinuousSeconds == before.expiryContinuousSeconds)
        #expect(after.commitmentID == before.commitmentID)
        _ = try await restarted.strengthen(.websites([TimingFixture.domain("x.com")]))
        source.advance(by: 100_000)
        let rebooted = daemon("second")
        #expect(await rebooted.remainingDurationIfActive == 3000)
        source.advance(by: 3001)
        let expired = daemon("second")
        #expect(await !expired.status().isActive)
        #expect(store.recover().checkpoint?.state.activeCommitment == nil)
    }

    @Test("Changing the calendar cannot enlarge the 24-hour running-time budget")
    func elapsedExtensionBoundary() async throws {
        let harness = await TimingHarness()
        _ = try await harness.authority.activateForTesting(TimingFixture.request(hours: 8))
        harness.monotonic.advance(by: 3600)
        harness.wall.advance(by: -86_400)
        let now = harness.wall.currentReading
        let limit = now.addingTimeInterval(23 * 3600)
        await #expect(
            throws: DaemonError.extensionExceedsActivationBoundary(latestPermittedEndTime: limit)
        ) {
            try await harness.authority.extend(to: .init(date: limit.addingTimeInterval(1)))
        }
        _ = try await harness.authority.extend(to: .init(date: limit))
        #expect(await harness.remainingDurationIfActive == 23 * 3600)
        harness.monotonic.advance(by: 23 * 3600)
        await #expect(throws: DaemonError.noActiveCommitment) {
            try await harness.authority.strengthen(.websites([TimingFixture.domain("x.com")]))
        }
    }

    @Test("The idle scheduler wakes for a new deadline with no UI or status poll")
    func deadlineAfterIdle() async throws {
        let authority = CommitmentAuthority()
        let scheduler = CommitmentClock(authority: authority)
        let log = StatusLog()
        _ = await authority.addStatusObserver { log.append($0) }
        await scheduler.start()
        _ = try await authority.activateForTesting(TimingFixture.request(seconds: 0.1))
        await waitUntil {
            if case .expired = log.statuses.last?.commitment { return true }
            return false
        }
        await scheduler.stop()
    }
}
