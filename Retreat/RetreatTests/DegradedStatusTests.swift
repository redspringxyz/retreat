import Foundation
import RetreatCore
import RetreatIPC
import RetreatStorage
import SwiftUI
import Testing

@testable import Retreat

/// What the main window does when the daemon reports Degraded (ui-spec §11,
/// ADR 0018; issue #15 stories 70–73, 76).
///
/// The window is a renderer: it goes Degraded when told, comes back only when
/// told, and raises the one notification ADR 0018 permits on the way in.
@MainActor
struct DegradedStatusTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeModel() -> (
        ActiveCommitmentModel, StubCommitmentAuthorityClient, RecordingNotificationPoster
    ) {
        let start = start
        let clock: @Sendable () -> Date = { start }
        let authority = StubCommitmentAuthorityClient(clock: clock)
        let notifier = RecordingNotificationPoster()
        let model = ActiveCommitmentModel(
            authority: authority,
            collection: SampleCollection.populatedStore(),
            notifier: notifier,
            clock: clock
        )
        return (model, authority, notifier)
    }

    private func status(
        health: CommitmentHealth,
        reason: DegradedReason = .pathUnverified,
        observedAt: Date? = nil
    ) -> DaemonStatus {
        SampleCollection.activeStatus(
            health: health,
            reason: reason,
            activatedAt: start,
            observedAt: observedAt ?? start
        )
    }

    // MARK: - The reason reaches the window

    /// 0006 reports *why*, and the window's one truth carries it all the way to
    /// the surfaces rather than flattening it to "degraded".
    @Test func theDegradedReasonReachesTheStatusCard() throws {
        let (model, _, _) = makeModel()

        model.apply(status(health: .degraded, reason: .recoveringFromCorruption))

        #expect(model.isDegraded)
        let presentation = try #require(model.degradedPresentation)
        #expect(presentation.reason == .recoveringFromCorruption)
        #expect(presentation.subject == .commitment)
        #expect(model.healthDetail == presentation.detail)
    }

    /// The fail-open pair — no Commitment, enforcement unverified — is Degraded
    /// with nothing running, and says so in its own words.
    @Test func failingOpenWithNoCommitmentGetsTheNoCommitmentTreatment() throws {
        let (model, _, _) = makeModel()

        model.apply(
            DaemonStatus(
                observedAt: start,
                commitment: .idle,
                enforcement: .degraded(.failedOpen),
                readiness: SampleCollection.validatedReadiness(asOf: start)
            )
        )

        #expect(model.status == .enforcementUnverified(.failedOpen))
        let presentation = try #require(model.degradedPresentation)
        #expect(presentation.subject == .noCommitment)
        #expect(presentation.reason == .failedOpen)
        #expect(model.isDegraded)
    }

    /// A Commitment that has failed open is not making those Websites
    /// unavailable, and the Scope heading may not say it is (ADR 0018).
    @Test func theScopeHeadingStopsClaimingBlockingWhenThereIsNone() {
        let (model, _, _) = makeModel()

        model.apply(status(health: .degraded, reason: .pathUnverified))
        #expect(model.scopeHeading == ActiveCommitmentCopy.scopeHeading)

        model.apply(status(health: .degraded, reason: .failedOpen))
        #expect(model.scopeHeading == DegradedCopy.scopeHeadingWhileNotBlocking)
        #expect(!model.scopeHeading.contains("blocked"))
    }

    @Test func aHealthyCommitmentHasNoDegradedPresentation() {
        let (model, _, _) = makeModel()
        model.apply(status(health: .healthy))

        #expect(model.degradedPresentation == nil)
        #expect(model.isDegraded == false)
        #expect(model.healthBadge == ActiveCommitmentCopy.healthyBadge)
    }

    // MARK: - Return to healthy only on evidence

    /// Story 73: no optimistic flip. The window leaves Degraded when — and only
    /// when — the daemon says enforcement is verified again.
    @Test func theWindowLeavesDegradedOnlyWhenTheDaemonSaysSo() {
        let (model, _, _) = makeModel()

        model.apply(status(health: .degraded, reason: .pathUnverified))
        #expect(model.isDegraded)

        // A push a minute later that still cannot verify: still Degraded.
        model.apply(
            status(
                health: .degraded,
                reason: .pathUnverified,
                observedAt: start.addingTimeInterval(60)
            )
        )
        #expect(model.isDegraded)

        model.apply(status(health: .healthy, observedAt: start.addingTimeInterval(120)))
        #expect(model.isDegraded == false)
    }

    /// Story 72 / ADR 0004: Degraded is never a lever. Strengthening stays
    /// available and unchanged, and nothing on the model can weaken anything.
    @Test func strengtheningStaysAvailableWhileDegraded() {
        let (model, _, _) = makeModel()
        model.apply(status(health: .degraded, reason: .failedOpen))

        model.presentStrengthenChooser()
        #expect(model.sheet == .chooser)
        #expect(StrengthenVerb.allCases.count == 3)
        #expect(model.extensionOptions.isEmpty == false)
    }

    // MARK: - The single notification

    @Test func crossingIntoDegradedPostsExactlyOneNotification() {
        let (model, _, notifier) = makeModel()

        model.apply(status(health: .healthy))
        model.apply(status(health: .degraded, reason: .pathUnverified))
        model.apply(
            status(
                health: .degraded,
                reason: .pathUnverified,
                observedAt: start.addingTimeInterval(60)
            )
        )

        #expect(notifier.posted == [.becameDegraded(.pathUnverified)])
    }

    /// Reopening the window onto a Commitment that is already Degraded is not a
    /// crossing: the daemon told the person once already, and the status card
    /// in front of them says the rest.
    @Test func openingOntoAnAlreadyDegradedCommitmentPostsNothing() {
        let (model, _, notifier) = makeModel()

        model.apply(status(health: .degraded, reason: .failedOpen))

        #expect(notifier.posted.isEmpty)
        #expect(model.isDegraded)
    }

    // MARK: - The treatment

    /// App Map decision #2 asks for a diagonal hatch, and the reason it is a
    /// hatch rather than a second shade of amber is that colour alone cannot
    /// carry a state this load-bearing. The texture has to actually cover the
    /// surface, including the corners the stripes slope in from.
    @Test func theHatchCoversTheWholeSurfaceIncludingTheCorners() {
        let hatch = DiagonalHatch(spacing: 10)
        let rect = CGRect(x: 0, y: 0, width: 100, height: 20)

        let offsets = hatch.stripeOffsets(in: rect)

        #expect(offsets.first == -20)
        #expect(offsets.count == 12)
        #expect(offsets.allSatisfy { $0 < rect.width })
        #expect(hatch.path(in: rect).isEmpty == false)
    }

    @Test func aZeroSizedSurfaceDrawsNothing() {
        #expect(DiagonalHatch().stripeOffsets(in: .zero).isEmpty)
        #expect(DiagonalHatch(spacing: 0).stripeOffsets(in: CGRect(x: 0, y: 0, width: 9, height: 9))
            .isEmpty)
    }

    // MARK: - Authorization

    /// The judgment call, tested: authorization is asked for when a Commitment
    /// is first armed — the first moment a notification could ever matter — not
    /// at launch, where it would be a permission prompt with nothing behind it.
    @Test func authorizationIsAskedForWhenACommitmentIsFirstArmed() {
        let (model, _, notifier) = makeModel()

        #expect(notifier.authorizationRequests == 0)

        model.apply(
            DaemonStatus(
                observedAt: start,
                commitment: .idle,
                readiness: SampleCollection.validatedReadiness(asOf: start)
            )
        )
        #expect(notifier.authorizationRequests == 0)

        model.apply(status(health: .healthy))
        #expect(notifier.authorizationRequests == 1)

        // Every subsequent push is the same Commitment; asking again would be
        // asking twice for one decision.
        model.apply(status(health: .healthy, observedAt: start.addingTimeInterval(60)))
        model.apply(status(health: .degraded, observedAt: start.addingTimeInterval(120)))
        #expect(notifier.authorizationRequests == 1)
    }
}
