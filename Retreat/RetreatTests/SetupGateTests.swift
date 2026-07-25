import Foundation
import RetreatCore
import RetreatIPC
import RetreatStorage
import Testing

@testable import Retreat

/// The main window's setup-incomplete gate (ui-spec §5 state 1, §6; ADR 0014;
/// issue #15 stories 27–28).
///
/// The rule the gate exists to make structural: until the end-to-end
/// enforcement test has passed, there is no entry point that starts a
/// Commitment. Not a disabled one — none.
@MainActor
struct SetupGateTests {
    private func viewModel(
        _ status: EnforcementStatus,
        store: CollectionStore? = nil
    ) -> CollectionViewModel {
        SampleCollection.viewModel(
            store: store ?? SampleCollection.populatedStore(),
            status: status
        )
    }

    // MARK: - The gate itself

    @Test func onlySetupIncompleteRaisesTheGate() {
        #expect(SetupGate.describing(.setupIncomplete) != nil)

        for other: EnforcementStatus in [
            .idle,
            .active(SampleCollection.commitment()),
            .expired(endedAt: .now),
            .enforcementUnverified(.failedOpen),
        ] {
            #expect(SetupGate.describing(other) == nil)
        }
    }

    /// ADR 0014: the gate names the one thing that has to happen, and offers the
    /// single path to it. Never a way around it.
    @Test func theGateOffersOneWayForwardAndNoWayAround() throws {
        let gate = try #require(SetupGate.describing(.setupIncomplete))

        #expect(gate.title == "Finish setting up Retreat")
        #expect(gate.actionTitle == "Finish setup…")
        #expect(gate.body.contains("end-to-end"))
        #expect(gate.body.contains("Commitment"))

        let corpus = gate.everyLine.joined(separator: " ").lowercased()
        for evasion in ["skip", "later", "anyway", "continue without", "ignore"] {
            #expect(!corpus.contains(evasion), "the gate offers “\(evasion)”")
        }
    }

    // MARK: - No start entry point

    /// The acceptance criterion: with the daemon reporting setup-incomplete, no
    /// start entry point is reachable — the control is not rendered at all.
    @Test func theStartEntryPointIsNotRenderedBeforeSetupPasses() {
        #expect(viewModel(.setupIncomplete).offersStartEntryPoint == false)
        #expect(viewModel(.setupIncomplete).setupGate != nil)
    }

    /// Fail-open is a different kind of no. Retreat could take a Commitment on
    /// once it can verify enforcement again, so the control stays and says why
    /// it cannot be pressed rather than vanishing (ADR 0018, ui-spec §2).
    @Test func failingOpenKeepsTheControlAndExplainsItself() throws {
        for reason in DegradedReason.allCases {
            let model = viewModel(.enforcementUnverified(reason))

            #expect(model.offersStartEntryPoint)
            let reason = try #require(model.startCommitmentUnavailableReason)
            #expect(reason.contains("won’t take on a Commitment"))
        }
    }

    /// Idle renders it, and so does an active Commitment — where the same
    /// control strengthens instead of starting (ADR 0006, story 30).
    @Test func theEntryPointIsRenderedWhereItLeadsSomewhere() {
        #expect(viewModel(.idle).offersStartEntryPoint)
        #expect(viewModel(.active(SampleCollection.commitment())).offersStartEntryPoint)
        #expect(viewModel(.active(SampleCollection.commitment(health: .degraded)))
            .offersStartEntryPoint)
    }

    /// An empty collection is not an enforcement problem: the control stays,
    /// disabled, saying what is missing (ui-spec §2 — never a mystery).
    @Test func anEmptyCollectionStillRendersTheEntryPoint() {
        let model = viewModel(.idle, store: SampleCollection.emptyStore())

        #expect(model.offersStartEntryPoint)
        #expect(
            model.startCommitmentUnavailableReason
                == "Add a Website first — a Commitment needs at least one."
        )
    }

    /// The quiet end-of-Commitment beat lasts seconds and resolves on its own.
    /// Pulling the control out and putting it back would be a flicker, not
    /// honesty.
    @Test func theExpiryBeatKeepsTheEntryPointInPlace() {
        #expect(viewModel(.expired(endedAt: .now)).offersStartEntryPoint)
    }
}
