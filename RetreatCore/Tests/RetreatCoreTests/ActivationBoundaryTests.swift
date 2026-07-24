import Foundation
import Testing

@testable import RetreatCore

@Suite("24-hour boundary math anchored to original activation (ADR 0004, stories 39–40)")
struct ActivationBoundaryTests {
    let activation = Date(timeIntervalSinceReferenceDate: 1_000_000)
    var boundary: ActivationBoundary { ActivationBoundary(activatedAt: activation) }

    func endTime(hoursAfterActivation hours: Double) -> ProjectedEndTime {
        ProjectedEndTime(date: activation.addingTimeInterval(hours * 3600))
    }

    @Test("The latest permitted End Time is original activation + 24h")
    func latestPermittedEndTime() {
        #expect(boundary.latestPermittedEndTime == activation.addingTimeInterval(24 * 3600))
        #expect(boundary.permits(endTime(hoursAfterActivation: 24)))
        #expect(!boundary.permits(endTime(hoursAfterActivation: 24.001)))
    }

    @Test("An extension within the boundary is permitted")
    func extensionWithinBoundary() {
        let ruling = boundary.rulingForExtension(
            from: endTime(hoursAfterActivation: 2),
            to: endTime(hoursAfterActivation: 6)
        )
        #expect(ruling == .permitted)
    }

    @Test("An extension may land exactly on the boundary")
    func extensionToExactBoundary() {
        let ruling = boundary.rulingForExtension(
            from: endTime(hoursAfterActivation: 20),
            to: endTime(hoursAfterActivation: 24)
        )
        #expect(ruling == .permitted)
    }

    @Test("An extension past the boundary is refused with the latest permitted End Time")
    func extensionPastBoundary() {
        let ruling = boundary.rulingForExtension(
            from: endTime(hoursAfterActivation: 20),
            to: endTime(hoursAfterActivation: 25)
        )
        #expect(
            ruling
                == .exceedsOriginalBoundary(
                    latestPermittedEndTime: activation.addingTimeInterval(24 * 3600)))
    }

    @Test("Repeated extensions are judged against original activation, not the latest extension")
    func repeatedExtensionsAnchored() {
        // First extension: 8h -> 16h. Permitted.
        #expect(
            boundary.rulingForExtension(
                from: endTime(hoursAfterActivation: 8), to: endTime(hoursAfterActivation: 16))
                == .permitted)
        // Second extension: 16h -> 24h. Still permitted — exactly at the cap.
        #expect(
            boundary.rulingForExtension(
                from: endTime(hoursAfterActivation: 16), to: endTime(hoursAfterActivation: 24))
                == .permitted)
        // Third extension: 24h -> 25h. The cap cannot be ratcheted past.
        #expect(
            boundary.rulingForExtension(
                from: endTime(hoursAfterActivation: 24), to: endTime(hoursAfterActivation: 25))
                == .exceedsOriginalBoundary(latestPermittedEndTime: boundary.latestPermittedEndTime)
        )
    }

    @Test("A proposal that is not strictly later does not strengthen")
    func nonStrengtheningProposal() {
        #expect(
            boundary.rulingForExtension(
                from: endTime(hoursAfterActivation: 6), to: endTime(hoursAfterActivation: 6))
                == .doesNotStrengthen)
        #expect(
            boundary.rulingForExtension(
                from: endTime(hoursAfterActivation: 6), to: endTime(hoursAfterActivation: 3))
                == .doesNotStrengthen)
    }

    @Test("Available extension headroom clamps at zero past the boundary")
    func extensionHeadroom() {
        #expect(
            boundary.maximumExtension(beyond: endTime(hoursAfterActivation: 20)) == 4 * 3600)
        #expect(boundary.maximumExtension(beyond: endTime(hoursAfterActivation: 24)) == 0)
        #expect(boundary.maximumExtension(beyond: endTime(hoursAfterActivation: 30)) == 0)
    }

    // MARK: CommitmentDuration cap

    @Test("A duration choice is bounded to (0, 24h]")
    func durationBounds() {
        #expect(CommitmentDuration.hours(24) != nil)
        #expect(CommitmentDuration.hours(25) == nil)
        #expect(CommitmentDuration.hours(0) == nil)
        #expect(CommitmentDuration.hours(-1) == nil)
        #expect(CommitmentDuration.minutes(25) != nil)
    }

    @Test("Decoding an out-of-bounds duration is rejected")
    func durationDecodeValidation() throws {
        let over = "90000".data(using: .utf8)!  // 25h in seconds
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(CommitmentDuration.self, from: over)
        }
        let ok = "3600".data(using: .utf8)!
        #expect(try JSONDecoder().decode(CommitmentDuration.self, from: ok).seconds == 3600)
    }

    // MARK: End Time is a projection

    @Test("Projected End Time is derived from remaining duration at an instant")
    func endTimeProjection() {
        let commitment = Commitment(
            activatedAt: activation,
            duration: CommitmentDuration.hours(4)!,
            scope: Scope(domains: [Domain("reddit.com")!])
        )
        let now = activation.addingTimeInterval(3600)
        // The projection renders remaining duration from `now`; the timing
        // engine (ticket 0004) owns actually decrementing it.
        #expect(
            commitment.projectedEndTime(asOf: now).date
                == now.addingTimeInterval(commitment.remainingDuration))
        #expect(commitment.boundary.activatedAt == activation)
        #expect(commitment.health == .healthy)
    }
}
