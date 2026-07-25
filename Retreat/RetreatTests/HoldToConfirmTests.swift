import Foundation
import Testing

@testable import Retreat

/// App Map decision #1: the final act of activation is a ~1.5 s press-and-hold.
/// It has to be impossible to fire by reflex — a click, a Return, a tap that
/// lands and lifts must all leave the Commitment unstarted.
@MainActor
struct HoldToConfirmTests {
    private func date(_ iso: String) -> Date {
        let parser = ISO8601DateFormatter()
        parser.timeZone = TimeZone(identifier: "UTC")!
        return parser.date(from: iso)!
    }

    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func theHoldLastsAboutOneAndAHalfSeconds() {
        #expect(HoldToConfirm.requiredDuration == 1.5)
    }

    @Test func nothingIsSatisfiedBeforeAHoldBegins() {
        let hold = HoldToConfirm()

        #expect(hold.isHolding == false)
        #expect(hold.progress(asOf: start) == 0)
        #expect(hold.isSatisfied(asOf: start) == false)
    }

    /// A single click is a press and a release at effectively the same
    /// instant. It must not begin a Commitment.
    @Test func aSingleClickDoesNotSatisfyTheHold() {
        var hold = HoldToConfirm()
        hold.begin(at: start)

        #expect(hold.isSatisfied(asOf: start) == false)

        hold.release()
        #expect(hold.isHolding == false)
        #expect(hold.isSatisfied(asOf: start.addingTimeInterval(10)) == false)
        #expect(hold.progress(asOf: start.addingTimeInterval(10)) == 0)
    }

    @Test func aHoldShorterThanTheThresholdDoesNotSatisfyIt() {
        var hold = HoldToConfirm()
        hold.begin(at: start)

        #expect(hold.isSatisfied(asOf: start.addingTimeInterval(1.49)) == false)
    }

    @Test func aHoldThatReachesTheThresholdSatisfiesIt() {
        var hold = HoldToConfirm()
        hold.begin(at: start)

        #expect(hold.isSatisfied(asOf: start.addingTimeInterval(1.5)))
        #expect(hold.isSatisfied(asOf: start.addingTimeInterval(3)))
    }

    /// Releasing cancels: the progress does not bank, so two half-holds are
    /// not one whole one.
    @Test func releasingResetsTheProgressRatherThanBankingIt() {
        var hold = HoldToConfirm()
        hold.begin(at: start)
        _ = hold.progress(asOf: start.addingTimeInterval(1.0))
        hold.release()
        hold.begin(at: start.addingTimeInterval(2))

        #expect(hold.isSatisfied(asOf: start.addingTimeInterval(3.0)) == false)
        #expect(hold.isSatisfied(asOf: start.addingTimeInterval(3.5)))
    }

    @Test func progressRunsFromZeroToOneAndStopsThere() {
        var hold = HoldToConfirm()
        hold.begin(at: start)

        #expect(hold.progress(asOf: start) == 0)
        #expect(abs(hold.progress(asOf: start.addingTimeInterval(0.75)) - 0.5) < 0.0001)
        #expect(hold.progress(asOf: start.addingTimeInterval(1.5)) == 1)
        #expect(hold.progress(asOf: start.addingTimeInterval(9)) == 1)
    }

    /// A clock that jumps backwards mid-hold must not read as progress, and a
    /// clock that jumps forwards must not complete a hold the finger never
    /// held. Both are measured on a monotonic reading in the view; this guards
    /// the model against a nonsensical instant either way.
    @Test func timeRunningBackwardsDoesNotSatisfyTheHold() {
        var hold = HoldToConfirm()
        hold.begin(at: start)

        #expect(hold.progress(asOf: start.addingTimeInterval(-30)) == 0)
        #expect(hold.isSatisfied(asOf: start.addingTimeInterval(-30)) == false)
    }
}
