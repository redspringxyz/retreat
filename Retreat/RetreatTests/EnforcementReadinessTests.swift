import Foundation
import Testing

@testable import Retreat

/// The pre-activation enforcement check (story 25, ADR 0014) as beat 3 uses it.
/// Ticket 0007 owns the real probe; this is the shape the flow gates on.
@MainActor
struct EnforcementReadinessTests {
    private func date(_ iso: String) -> Date {
        let parser = ISO8601DateFormatter()
        parser.timeZone = TimeZone(identifier: "UTC")!
        return parser.date(from: iso)!
    }

    @Test func afreshReadyResultPermitsConfirmation() {
        let checked = date("2026-07-25T14:00:00Z")
        let result = ReadinessResult(readiness: .ready, checkedAt: checked)

        #expect(result.permitsConfirmation(asOf: checked))
        #expect(result.permitsConfirmation(asOf: checked.addingTimeInterval(30)))
    }

    /// A result Retreat gathered a while ago is no longer evidence. It has to
    /// be re-established before an irreversible action rests on it.
    @Test func aStaleReadyResultDoesNotPermitConfirmation() {
        let checked = date("2026-07-25T14:00:00Z")
        let result = ReadinessResult(readiness: .ready, checkedAt: checked)
        let stale = checked.addingTimeInterval(ReadinessResult.maximumAge + 1)

        #expect(result.isFresh(asOf: stale) == false)
        #expect(result.permitsConfirmation(asOf: stale) == false)
    }

    /// A result timestamped in the future — a clock change between check and
    /// confirm — is not treated as fresh either.
    @Test func aResultFromTheFutureIsNotTreatedAsFresh() {
        let checked = date("2026-07-25T14:00:00Z")
        let result = ReadinessResult(readiness: .ready, checkedAt: checked)

        #expect(result.isFresh(asOf: checked.addingTimeInterval(-5)) == false)
    }

    @Test func aNotReadyResultNeverPermitsConfirmation() {
        let checked = date("2026-07-25T14:00:00Z")
        let result = ReadinessResult(readiness: .notReady(.filterNotResponding), checkedAt: checked)

        #expect(result.isFresh(asOf: checked))
        #expect(result.permitsConfirmation(asOf: checked) == false)
    }

    @Test func theStubReportsWhateverItWasToldTo() async {
        let ready = StubEnforcementReadinessChecker(readiness: .ready)
        let refusing = StubEnforcementReadinessChecker(readiness: .notReady(.enforcementUnproven))

        #expect(await ready.checkReadiness() == .ready)
        #expect(await refusing.checkReadiness() == .notReady(.enforcementUnproven))
    }
}
