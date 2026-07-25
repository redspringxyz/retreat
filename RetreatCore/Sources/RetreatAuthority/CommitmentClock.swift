import Foundation
import RetreatIPC

/// The daemon's clock: the one component that consumes a Commitment's remaining
/// duration, and the reason a local administrator cannot shorten a Commitment by
/// changing the wall clock or the time zone (ADR 0015).
///
/// It samples a sleep-aware monotonic counter and hands the measured difference
/// to ``CommitmentAuthority/consumeRunningTime(_:)``. The wall clock is read for
/// exactly one purpose — noticing that the *rendering* of the End Time has
/// changed so surfaces can be told — and never to decide how much duration is
/// left.
public actor CommitmentClock {
    /// The timing engine's tuning numbers, with the reasoning that picked them.
    public struct Cadence: Sendable {
        /// How often the monotonic counter is sampled. Named for the interval
        /// rather than the event, so it never reads as ``CommitmentClock/tick()``.
        ///
        /// **Why one second.** It is the resolution the product promises — a
        /// remaining duration surfaces show to the second, and an expiry that
        /// lands within a second of the End Time — and sampling a counter costs
        /// nothing. It is deliberately *not* the durability cadence: writing a
        /// file every second would be real wear for no guarantee, so
        /// ``checkpointInterval`` is separate.
        public let tickInterval: Duration

        /// How much consumed running time may sit in memory before it is written
        /// down.
        ///
        /// **Why 60 seconds.** The interval trades flash wear against the
        /// worst-case giveback from an abrupt power loss. At one minute the
        /// daemon writes a few hundred bytes about 1,440 times a day while a
        /// Commitment is active — nothing to an SSD — and the most a power cut
        /// can forgive is one minute of a Commitment that lasts at most 24
        /// hours. The direction matters more than the size: an unwritten second
        /// makes a Commitment marginally *longer*, so the giveback can never be
        /// used as a bypass, whereas a shorter interval buys precision the
        /// product does not need with writes it would repeat forever. Ticket
        /// 0006 owns the real durability protocol and may revisit this.
        public let checkpointInterval: TimeInterval

        /// How large a gap between two samples means the Mac was asleep (or the
        /// daemon was starved) rather than simply ticking.
        ///
        /// **Why 10 seconds.** It has to be comfortably above the tick interval
        /// and any scheduling jitter, and far below anything a user would call a
        /// nap. A gap this size gets the consumed time written down immediately
        /// instead of waiting for the checkpoint cadence, because a sleeping Mac
        /// is exactly where power runs out, and it re-renders the projection at
        /// once so a waking surface never shows a stale End Time.
        public let sleepGapThreshold: TimeInterval

        /// How far the wall clock may disagree with the monotonic counter over
        /// one window before the disagreement counts as the clock having been
        /// *set* rather than having simply run.
        ///
        /// **Why 2 seconds.** Both counters advance through sleep, so an honest
        /// window sees them agree to within scheduling jitter and NTP slew, which
        /// is milliseconds. Anything past a couple of seconds is a clock that was
        /// set — by System Settings, by `date`, by a time-zone-driven jump — and
        /// the only correct response is to re-render the projection. Remaining
        /// duration is untouchable from here.
        public let wallClockJumpTolerance: TimeInterval

        public init(
            tickInterval: Duration = .seconds(1),
            checkpointInterval: TimeInterval = 60,
            sleepGapThreshold: TimeInterval = 10,
            wallClockJumpTolerance: TimeInterval = 2
        ) {
            self.tickInterval = tickInterval
            self.checkpointInterval = checkpointInterval
            self.sleepGapThreshold = sleepGapThreshold
            self.wallClockJumpTolerance = wallClockJumpTolerance
        }

        /// The cadence the daemon runs.
        public static let daemon = Cadence()
    }

    private let authority: CommitmentAuthority
    private let monotonic: any MonotonicTimeSource
    private let wallClock: @Sendable () -> Date
    private let cadence: Cadence
    private let projectionInvalidations: any ProjectionInvalidationSource

    /// Running time consumed since the last durable checkpoint.
    private var unrecordedConsumption: TimeInterval = 0

    /// The previous monotonic reading, or `nil` before the first sample.
    private var lastReading: TimeInterval?

    /// How far the wall clock sat from the monotonic counter at the previous
    /// sample.
    ///
    /// An honest wall clock keeps a near-constant offset from a counter that also
    /// runs through sleep; the offset only moves when the clock is *set*. Kept as
    /// the offset rather than the raw reading so the two baselines cannot drift
    /// apart — the one thing the wall clock is allowed to tell this engine is
    /// "I was changed".
    private var lastClockOffset: TimeInterval?

    /// Whether a Commitment was active at the previous sample.
    ///
    /// Only running time measured across a window that *began* with a
    /// Commitment already active is charged. The window straddling activation is
    /// therefore given back — at most one tick, and in the strict direction:
    /// a Commitment can only come out marginally longer, never shorter.
    private var wasActiveAtLastSample = false

    /// The metronome, while it is running.
    private var tickTask: Task<Void, Never>?

    /// The subscription to system events that change how the End Time reads.
    private var invalidationTask: Task<Void, Never>?

    /// Bumped by ``stop()``. A tick suspended on the authority when the clock is
    /// stopped resumes into a different generation and charges nothing, so
    /// "stopped" means stopped rather than "stopped after one more sample".
    private var generation = 0

    public init(
        authority: CommitmentAuthority,
        monotonicTimeSource: any MonotonicTimeSource = ContinuousMonotonicTimeSource(),
        wallClock: @escaping @Sendable () -> Date = { Date() },
        cadence: Cadence = .daemon,
        projectionInvalidations: any ProjectionInvalidationSource =
            SystemProjectionInvalidationSource()
    ) {
        self.authority = authority
        self.monotonic = monotonicTimeSource
        self.wallClock = wallClock
        self.cadence = cadence
        self.projectionInvalidations = projectionInvalidations
    }

    /// Starts sampling on ``Cadence/tickInterval``. Idempotent.
    ///
    /// The waits use `Task.sleep(for:)`, which measures on Swift's
    /// `ContinuousClock` — the same sleep-inclusive counter this engine samples —
    /// so a wait that begins before the Mac sleeps still comes due after it
    /// wakes, and the woken tick charges the whole gap.
    public func start() {
        guard tickTask == nil else { return }
        let interval = cadence.tickInterval
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return  // cancelled
                }
                await self?.tick()
            }
        }

        let invalidations = projectionInvalidations.invalidations()
        invalidationTask = Task { [weak self] in
            for await _ in invalidations {
                // Every one of these events means the same thing and gets the
                // same answer: re-render the projection. There is deliberately no
                // branch here that could reach remaining duration.
                await self?.reprojectAfterSystemTimeChange()
            }
        }
    }

    /// Re-renders the projection after the system's idea of the time changed.
    private func reprojectAfterSystemTimeChange() async {
        // Take the new offset, so the tick that follows does not report the same
        // jump a second time. Sampling the counter here is free and changes no
        // accounting: the tick's own baseline is untouched, so the running time
        // measured across this window is still charged in full.
        lastClockOffset = clockOffset(wall: wallClock(), monotonic: monotonic.secondsSinceOrigin)
        guard await authority.hasActiveCommitment else { return }
        await authority.reprojectEndTime()
    }

    /// The wall clock's distance from the monotonic counter, in seconds.
    private func clockOffset(wall: Date, monotonic reading: TimeInterval) -> TimeInterval {
        wall.timeIntervalSinceReferenceDate - reading
    }

    /// Stops the metronome. Consumes nothing further until ``start()`` is called
    /// again, and cannot itself change any Commitment's remaining duration —
    /// stopping the clock is not a way to end a Commitment early, it is only a way
    /// for the daemon to stop measuring while it shuts down.
    public func stop() {
        tickTask?.cancel()
        tickTask = nil
        invalidationTask?.cancel()
        invalidationTask = nil
        generation += 1
        // Forget the baseline, so a clock that starts again measures from then
        // rather than back-charging an interval nothing was watching.
        lastReading = nil
        lastClockOffset = nil
        wasActiveAtLastSample = false
    }

    /// Samples the monotonic counter, consumes whatever running time has passed
    /// since the previous sample, and re-renders the projection when the calendar
    /// underneath it moved.
    ///
    /// Public so duration accounting can be tested without waiting for real
    /// time; in the daemon it is driven by the metronome in ``start()``.
    public func tick() async {
        let sampledGeneration = generation
        let reading = monotonic.secondsSinceOrigin
        let offset = clockOffset(wall: wallClock(), monotonic: reading)
        let isActive = await authority.hasActiveCommitment

        // Stopped while this tick was suspended on the authority: charge nothing,
        // and leave the baselines as `stop()` left them.
        guard sampledGeneration == generation else { return }

        let previousReading = lastReading
        let previousOffset = lastClockOffset
        let wasActive = wasActiveAtLastSample
        lastReading = reading
        lastClockOffset = offset
        wasActiveAtLastSample = isActive

        // The first sample of a process — including a daemon that has just
        // restarted — establishes a baseline and charges nothing. Restart
        // recovery is the durable checkpoint's job, never a delta.
        guard let previousReading else { return }

        let elapsed = reading - previousReading
        // A reading that went *backwards* means the counter's origin moved, which
        // only happens at boot. That is evidence the Mac was powered off, and
        // powered-off time is not consumed (ADR 0015, story 43) — so nothing is
        // charged and the next window measures against the new origin.
        //
        // The projection still moved, though, and by more than anything else
        // here: the End Time is remaining duration laid onto the calendar from
        // *now*, and now is on the far side of however long the Mac was off. That
        // is exactly the case story 46 names, so surfaces are told before this
        // returns.
        guard elapsed > 0 else {
            if isActive { await authority.reprojectEndTime() }
            return
        }

        // The wall clock moved away from the counter it should keep pace with, so
        // it was *set*: a time-zone-driven jump, System Settings, `date`, or an
        // attempted rollback. That changes the calendar rendering of the End Time
        // and nothing else.
        let clockWasSet =
            previousOffset.map { abs(offset - $0) > cadence.wallClockJumpTolerance } ?? false
        let wokeFromAGap = elapsed >= cadence.sleepGapThreshold

        // Set when consuming the running time already pushed a fresh status, so
        // the re-render below does not repeat one surfaces have just had.
        var alreadyReRendered = false
        if wasActive {
            unrecordedConsumption += elapsed
            let durable = wokeFromAGap || unrecordedConsumption >= cadence.checkpointInterval
            let status = await authority.consumeRunningTime(
                elapsed,
                recording: durable ? .durable : .inMemory
            )
            // Expiry is written and announced by the authority whatever the
            // cadence said, so nothing is left owing once the Commitment ends.
            if durable || !status.isActive {
                unrecordedConsumption = 0
                alreadyReRendered = true
            }
        }

        if isActive, clockWasSet || wokeFromAGap, !alreadyReRendered {
            await authority.reprojectEndTime()
        }
    }
}
