import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// The product's entire notification surface (ui-spec §14, ADR 0011, ADR 0018;
/// issue #15 story 71).
///
/// Two notifications exist: one on the crossing into Degraded, and one quiet
/// one when a Commitment ends. Nothing else — no progress, no encouragement, no
/// blocked-attempt alerts.
@MainActor
struct RetreatNotificationTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Fixtures

    private func active(
        health: CommitmentHealth,
        reason: DegradedReason? = nil,
        observedAt: Date? = nil
    ) -> DaemonStatus {
        let observed = observedAt ?? start
        let enforcement: EnforcementHealthStatus =
            health == .degraded ? .degraded(reason ?? .pathUnverified) : .healthy
        return DaemonStatus(
            observedAt: observed,
            commitment: .active(
                ActiveCommitmentStatus(
                    activatedAt: start,
                    scopeGeneration: 1,
                    scope: [Domain("reddit.com")!],
                    remainingDuration: 90 * 60,
                    projectedEndTime: ProjectedEndTime(
                        projectingFrom: observed,
                        remainingDuration: 90 * 60
                    ),
                    latestPermittedEndTime: ActivationBoundary(activatedAt: start)
                        .latestPermittedEndTime,
                    health: health
                )
            ),
            enforcement: enforcement,
            readiness: EnforcementReadinessReport(
                filterIsArmed: true,
                validation: .passed,
                validatedAt: observed
            )
        )
    }

    private func expired(at instant: Date? = nil) -> DaemonStatus {
        let ended = instant ?? start
        return DaemonStatus(
            observedAt: ended,
            commitment: .expired(endedAt: ended),
            readiness: EnforcementReadinessReport(
                filterIsArmed: true,
                validation: .passed,
                validatedAt: ended
            )
        )
    }

    private func collect(
        _ statuses: [DaemonStatus],
        edges: NotificationEdges = NotificationEdges()
    ) -> [RetreatNotification] {
        var edges = edges
        return statuses.flatMap { edges.notifications(for: $0) }
    }

    // MARK: - Exactly one per crossing

    /// ADR 0018: one notification on the transition into Degraded.
    @Test func theCrossingIntoDegradedRaisesExactlyOneNotification() {
        let raised = collect([
            active(health: .healthy),
            active(health: .degraded, reason: .pathUnverified),
        ])

        #expect(raised == [.becameDegraded(.pathUnverified, subject: .commitment)])
    }

    /// The acceptance criterion: retries that keep failing are not news. The
    /// person has already been told once.
    @Test func repeatedDegradedPushesRaiseNoFurtherNotifications() {
        let raised = collect(
            [active(health: .healthy)]
                + (0..<12).map { active(health: .degraded, observedAt: start.addingTimeInterval(Double($0) * 60)) }
        )

        #expect(raised.count == 1)
    }

    /// A retry that fails for a *different* reason updates what the window says
    /// but is still the same episode — 0006's machine already refuses to emit a
    /// second event, and this side must not invent one either.
    @Test func aChangedReasonWithinOneEpisodeRaisesNoSecondNotification() {
        let raised = collect([
            active(health: .healthy),
            active(health: .degraded, reason: .recoveringFromCorruption),
            active(health: .degraded, reason: .pathUnverified),
            active(health: .degraded, reason: .failedOpen),
        ])

        #expect(raised == [.becameDegraded(.recoveringFromCorruption, subject: .commitment)])
    }

    /// The acceptance criterion: healthy → Degraded → healthy → Degraded is two
    /// crossings, and therefore two notifications.
    @Test func aSecondCrossingAfterRecoveryRaisesASecondNotification() {
        let raised = collect([
            active(health: .healthy),
            active(health: .degraded, reason: .pathUnverified),
            active(health: .degraded, reason: .pathUnverified),
            active(health: .healthy),
            active(health: .degraded, reason: .failedOpen),
        ])

        #expect(
            raised == [
                .becameDegraded(.pathUnverified, subject: .commitment),
                .becameDegraded(.failedOpen, subject: .commitment),
            ]
        )
    }

    /// The reconnect rule. A status stream that drops and comes back re-delivers
    /// the state it left; the *first* status a watcher ever sees is a report of
    /// where things already stand, never a crossing.
    @Test func aFirstStatusThatIsAlreadyDegradedRaisesNothing() {
        let raised = collect([
            active(health: .degraded, reason: .failedOpen),
            active(health: .degraded, reason: .failedOpen),
        ])

        #expect(raised.isEmpty)
    }

    /// Fail-open with nothing running is Degraded too (ADR 0018, stories 69–70).
    @Test func failingOpenWithNoCommitmentRaisesItsOwnNotification() {
        let idle = DaemonStatus(
            observedAt: start,
            commitment: .idle,
            readiness: EnforcementReadinessReport(
                filterIsArmed: true,
                validation: .passed,
                validatedAt: start
            )
        )
        let failedOpen = DaemonStatus(
            observedAt: start,
            commitment: .idle,
            enforcement: .degraded(.failedOpen),
            readiness: EnforcementReadinessReport(
                filterIsArmed: true,
                validation: .passed,
                validatedAt: start
            )
        )

        #expect(
            collect([idle, failedOpen])
                == [.becameDegraded(.failedOpen, subject: .noCommitment)]
        )
    }

    // MARK: - Expiry

    /// ui-spec §14: one quiet notification when a Commitment ends.
    @Test func aCommitmentEndingRaisesOneQuietNotification() {
        let raised = collect([
            active(health: .healthy),
            expired(),
            expired(),
        ])

        #expect(raised == [.commitmentEnded])
    }

    /// Reopening the app onto an already-ended Commitment is not the moment it
    /// ended.
    @Test func aFirstStatusThatIsAlreadyExpiredRaisesNothing() {
        #expect(collect([expired()]).isEmpty)
    }

    /// The whole surface, enumerated. If a third kind of notification ever
    /// appears, this fails.
    @Test func onlyTwoKindsOfNotificationExist() {
        let raised = collect([
            active(health: .healthy),
            active(health: .degraded),
            active(health: .healthy),
            expired(),
        ])

        #expect(raised.count == 2)
        #expect(raised.contains(.commitmentEnded))
        #expect(raised.contains(.becameDegraded(.pathUnverified, subject: .commitment)))
    }

    // MARK: - Content

    @Test func everyNotificationSaysSomethingHonestAndUsesCanonicalTerms() {
        let everyNotification: [RetreatNotification] =
            [.commitmentEnded]
            + DegradedSubject.allCases.flatMap { subject in
                DegradedReason.allCases.map { .becameDegraded($0, subject: subject) }
            }

        for notification in everyNotification {
            #expect(!notification.title.isEmpty)
            #expect(!notification.body.isEmpty)
            #expect(!notification.identifier.isEmpty)

            let corpus = (notification.title + " " + notification.body).lowercased()
            for forbidden in ["failed", "disabled", "broken", "inactive"] {
                #expect(!corpus.contains(forbidden))
            }
            #expect(corpus.range(of: #"\boff\b"#, options: .regularExpression) == nil)
        }
    }

    /// ADR 0011: no history, no counts, no "time saved". The expiry
    /// notification is one quiet line.
    @Test func theExpiryNotificationCarriesNoStatistics() {
        let ended = RetreatNotification.commitmentEnded

        #expect(ended.title == "Your Commitment has ended.")
        #expect(ended.body == "Those Websites are available again.")
    }

    /// A notification identifier per episode kind, so a second delivery of the
    /// same one replaces rather than stacks.
    @Test func degradedNotificationsShareOneIdentifier() {
        let identifiers = Set(
            DegradedReason.allCases.map {
                RetreatNotification.becameDegraded($0, subject: .commitment).identifier
            }
        )

        #expect(identifiers.count == 1)
        #expect(
            RetreatNotification.commitmentEnded.identifier
                != RetreatNotification.becameDegraded(.failedOpen, subject: .commitment)
                    .identifier
        )
    }
}
