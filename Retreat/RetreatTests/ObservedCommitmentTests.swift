import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// The arithmetic behind the live status card: what the window is allowed to
/// derive from the daemon's last push, and what it must never invent
/// (ADR 0015, ticket 0004's push cadence).
@MainActor
struct ObservedCommitmentTests {
    private let activatedAt = Date(timeIntervalSince1970: 1_800_000_000)

    private func commitment(
        remaining: TimeInterval = 3600,
        observedAt: Date? = nil,
        activatedAt: Date? = nil,
        scope: Set<Domain> = [Domain("reddit.com")!],
        generation: Int = 1,
        health: CommitmentHealth = .healthy
    ) -> ObservedCommitment {
        let start = activatedAt ?? self.activatedAt
        let observed = observedAt ?? start
        return ObservedCommitment(
            status: ActiveCommitmentStatus(
                activatedAt: start,
                scopeGeneration: generation,
                scope: scope,
                remainingDuration: remaining,
                projectedEndTime: ProjectedEndTime(
                    projectingFrom: observed,
                    remainingDuration: remaining
                ),
                latestPermittedEndTime: ActivationBoundary(activatedAt: start)
                    .latestPermittedEndTime,
                health: health
            ),
            observedAt: observed
        )
    }

    // MARK: - The local countdown

    /// The daemon pushes about once a minute; the countdown has to move in
    /// between, and it moves by subtracting measured time from the number the
    /// daemon supplied — never by keeping a duration of its own.
    @Test func remainingDurationDecaysBetweenPushes() {
        let observed = commitment(remaining: 3600)

        #expect(observed.remainingDuration(asOf: activatedAt) == 3600)
        #expect(observed.remainingDuration(asOf: activatedAt.addingTimeInterval(45)) == 3555)
    }

    /// A clock set backwards must not grow the remaining duration. Elapsed time
    /// is clamped at zero, so the worst a backwards clock can do is stall the
    /// countdown until the daemon pushes again.
    @Test func aBackwardsClockCannotAddRemainingDuration() {
        let observed = commitment(remaining: 3600)

        let remaining = observed.remainingDuration(asOf: activatedAt.addingTimeInterval(-9999))

        #expect(remaining == 3600)
    }

    @Test func remainingDurationNeverGoesBelowZero() {
        let observed = commitment(remaining: 60)

        #expect(observed.remainingDuration(asOf: activatedAt.addingTimeInterval(600)) == 0)
    }

    /// The End Time is the projection of the firm number, so while running
    /// normally it stays put: every second consumed is a second added to `now`.
    @Test func theProjectedEndTimeHoldsStillWhileTheCountdownRuns() {
        let observed = commitment(remaining: 3600)

        let atPush = observed.projectedEndTime(asOf: activatedAt)
        let aMinuteLater = observed.projectedEndTime(asOf: activatedAt.addingTimeInterval(60))

        #expect(atPush == aMinuteLater)
        #expect(atPush.date == activatedAt.addingTimeInterval(3600))
    }

    // MARK: - The 24-hour boundary

    @Test func aFreshCommitmentHasRoomToExtend() {
        let observed = commitment(remaining: 3600)

        #expect(observed.maximumExtension(asOf: activatedAt) == 23 * 3600)
    }

    /// The boundary is anchored to the original activation, so a Commitment
    /// already running to it has nothing left to add.
    @Test func aCommitmentRunningToTheBoundaryHasNoExtensionLeft() {
        let observed = commitment(
            remaining: 24 * 3600,
            observedAt: activatedAt,
            activatedAt: activatedAt
        )

        #expect(observed.maximumExtension(asOf: activatedAt) == 0)
    }

    // MARK: - A projection that moved later (ADR 0015, story 46)

    /// Powered-off time does not consume the duration, so the same remaining
    /// duration observed much later projects a much later End Time.
    @Test func aShutdownMovesTheProjectionLater() {
        let before = commitment(remaining: 3600, observedAt: activatedAt)
        let after = commitment(
            remaining: 3600,
            observedAt: activatedAt.addingTimeInterval(8 * 3600)
        )

        #expect(after.projectionMovedLater(than: before))
    }

    /// Ordinary running does not: whatever was consumed came off the remaining
    /// duration, so the End Time reads the same.
    @Test func ordinaryRunningDoesNotLookLikeAShutdown() {
        let before = commitment(remaining: 3600, observedAt: activatedAt)
        let after = commitment(
            remaining: 3600 - 60,
            observedAt: activatedAt.addingTimeInterval(60)
        )

        #expect(after.projectionMovedLater(than: before) == false)
    }

    /// An extension moves the End Time later too — but by *adding* remaining
    /// duration, so it must not be explained as a Mac that was shut down.
    @Test func anExtensionIsNotMistakenForAShutdown() {
        let before = commitment(remaining: 3600, observedAt: activatedAt)
        let extended = commitment(
            remaining: 3600 + 2 * 3600,
            observedAt: activatedAt.addingTimeInterval(1)
        )

        #expect(extended.projectionMovedLater(than: before) == false)
    }

    @Test func aShiftedCalendarLimitPreservesTheElapsedBudget() {
        let observedAt = activatedAt.addingTimeInterval(48 * 3600)
        let active = ActiveCommitmentStatus(
            activatedAt: activatedAt, scopeGeneration: 1, scope: [Domain("example.com")!],
            remainingDuration: 3600,
            projectedEndTime: ProjectedEndTime(date: observedAt.addingTimeInterval(3600)),
            latestPermittedEndTime: observedAt.addingTimeInterval(3 * 3600), health: .healthy)
        let observed = ObservedCommitment(status: active, observedAt: observedAt)
        #expect(observed.maximumExtension(asOf: observedAt) == 2 * 3600)
    }

    // MARK: - Scope

    @Test func theScopeIsOfferedAsADomainModelScopeSoCoverageIsHierarchical() {
        let observed = commitment(scope: [Domain("reddit.com")!], generation: 3)

        #expect(observed.scope.generation == 3)
        #expect(observed.scope.covers(Domain("old.reddit.com")!))
        #expect(observed.scope.covers(Domain("example.com")!) == false)
    }

    @Test func theScopeIsOrderedForDisplay() {
        let observed = commitment(
            scope: [Domain("youtube.com")!, Domain("instagram.com")!, Domain("reddit.com")!]
        )

        #expect(observed.orderedDomains.map(\.name) == [
            "instagram.com", "reddit.com", "youtube.com",
        ])
    }
}
