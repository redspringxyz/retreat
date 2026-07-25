import Foundation
import RetreatCore
import Testing

@testable import RetreatAuthority

@Suite("The enforcement-health machine (ADR 0018, stories 70–73)")
struct EnforcementHealthMachineTests {

    // MARK: - Crossing into Degraded

    @Test("Healthy → Degraded announces the crossing exactly once")
    func crossingIntoDegradedAnnouncesOnce() {
        var machine = EnforcementHealthMachine(phase: .healthy)

        #expect(machine.degrade(.pathUnverified) == .enteredDegraded(.pathUnverified))
        #expect(machine.status == .degraded(.pathUnverified))
    }

    /// Story 71 and ui-spec §11: exactly one notification per crossing, no
    /// repeats and no escalation. Retry failures are the common case and must
    /// stay silent.
    @Test("Repeated failures while Degraded announce nothing")
    func repeatedFailuresAnnounceNothing() {
        var machine = EnforcementHealthMachine(phase: .healthy)
        _ = machine.degrade(.recoveringFromCorruption)

        for _ in 0..<10 {
            #expect(machine.degrade(.recoveringFromCorruption) == nil)
        }
        #expect(machine.status == .degraded(.recoveringFromCorruption))
    }

    @Test("A later cause updates the stated reason without a second announcement")
    func laterCauseUpdatesTheReasonSilently() {
        var machine = EnforcementHealthMachine(phase: .healthy)
        _ = machine.degrade(.recoveringFromCorruption)

        #expect(machine.degrade(.failedOpen) == nil)
        #expect(machine.status == .degraded(.failedOpen))
    }

    // MARK: - Returning to healthy

    @Test("Degraded returns to healthy only on verified enforcement")
    func returnToHealthyNeedsVerification() {
        var machine = EnforcementHealthMachine(phase: .healthy)
        _ = machine.degrade(.pathUnverified)

        #expect(machine.recordVerification(.unverified(.pathUnverified)) == nil)
        #expect(machine.status == .degraded(.pathUnverified))

        #expect(machine.recordVerification(.verified) == .returnedToHealthy)
        #expect(machine.status == .healthy)
    }

    @Test("A second healthy→degraded crossing announces again")
    func aSecondCrossingAnnouncesAgain() {
        var machine = EnforcementHealthMachine(phase: .healthy)
        _ = machine.degrade(.pathUnverified)
        _ = machine.recordVerification(.verified)

        #expect(machine.degrade(.pathUnverified) == .enteredDegraded(.pathUnverified))
    }

    @Test("Verification while already healthy is not a transition (no VPN noise)")
    func verificationWhileHealthyAnnouncesNothing() {
        var machine = EnforcementHealthMachine(phase: .healthy)
        #expect(machine.recordVerification(.verified) == nil)
        #expect(machine.status == .healthy)
    }

    // MARK: - Restoration after a restart

    /// A daemon that has just restarted has not yet established that the Scope
    /// is in force, so it may not answer healthy — but a restart is not a
    /// healthy→degraded crossing and must not notify anyone.
    @Test("Restoring reports Degraded and announces nothing")
    func restoringIsDegradedButSilent() {
        let machine = EnforcementHealthMachine(phase: .restoring)
        #expect(machine.status.health == .degraded)
        #expect(machine.status.isHealthy == false)
    }

    @Test("Successful restoration reaches healthy with no announcement")
    func successfulRestorationIsSilent() {
        var machine = EnforcementHealthMachine(phase: .restoring)
        #expect(machine.confirmRestored() == nil)
        #expect(machine.status == .healthy)
    }

    @Test("Failed restoration announces the one Degraded transition")
    func failedRestorationAnnouncesOnce() {
        var machine = EnforcementHealthMachine(phase: .restoring)
        #expect(machine.degrade(.failedOpen) == .enteredDegraded(.failedOpen))
        #expect(machine.degrade(.failedOpen) == nil)
    }

    @Test("Restoration cannot be confirmed out of Degraded — that needs verification")
    func confirmRestoredDoesNotHealADegradedMachine() {
        var machine = EnforcementHealthMachine(phase: .healthy)
        _ = machine.degrade(.failedOpen)

        #expect(machine.confirmRestored() == nil)
        #expect(machine.status == .degraded(.failedOpen))
    }
}

@Suite("Recovery retry backoff (story 72)")
struct RecoveryBackoffTests {
    @Test("Delays grow geometrically from the first attempt")
    func delaysGrow() {
        let backoff = RecoveryBackoff(initialDelay: 5, multiplier: 2, maximumDelay: 300)
        #expect(backoff.delay(forAttempt: 1) == 5)
        #expect(backoff.delay(forAttempt: 2) == 10)
        #expect(backoff.delay(forAttempt: 3) == 20)
        #expect(backoff.delay(forAttempt: 4) == 40)
    }

    @Test("Delays are capped, so retries continue at a steady cadence to the End Time")
    func delaysAreCapped() {
        let backoff = RecoveryBackoff.daemon
        for attempt in 1...200 {
            #expect(backoff.delay(forAttempt: attempt) <= backoff.maximumDelay)
        }
        #expect(backoff.delay(forAttempt: 200) == backoff.maximumDelay)
    }

    @Test("A non-positive attempt still yields the first delay rather than zero")
    func attemptsAreClamped() {
        let backoff = RecoveryBackoff.daemon
        #expect(backoff.delay(forAttempt: 0) == backoff.initialDelay)
        #expect(backoff.delay(forAttempt: -3) == backoff.initialDelay)
    }
}

@Suite("Material network-path changes (stories 75–77)")
struct NetworkPathSnapshotTests {
    @Test("An identical path is not a material change")
    func identicalPathIsNotMaterial() {
        let path = NetworkPathSnapshot(isSatisfied: true, usesVPN: false, interfaces: ["en0"])
        #expect(path.isMaterialChange(from: path) == false)
    }

    @Test("A VPN coming up is material")
    func vpnAppearanceIsMaterial() {
        let before = NetworkPathSnapshot(isSatisfied: true, usesVPN: false, interfaces: ["en0"])
        let after = NetworkPathSnapshot(
            isSatisfied: true, usesVPN: true, interfaces: ["en0", "utun4"])
        #expect(after.isMaterialChange(from: before))
        #expect(before.isMaterialChange(from: after))
    }

    @Test("Swapping Wi-Fi for Ethernet is material")
    func interfaceSwapIsMaterial() {
        let wifi = NetworkPathSnapshot(isSatisfied: true, usesVPN: false, interfaces: ["en0"])
        let ethernet = NetworkPathSnapshot(isSatisfied: true, usesVPN: false, interfaces: ["en5"])
        #expect(ethernet.isMaterialChange(from: wifi))
    }

    @Test("Losing and regaining the path is material")
    func reachabilityChangeIsMaterial() {
        let up = NetworkPathSnapshot(isSatisfied: true, usesVPN: false, interfaces: ["en0"])
        let down = NetworkPathSnapshot(isSatisfied: false, usesVPN: false, interfaces: [])
        #expect(down.isMaterialChange(from: up))
        #expect(up.isMaterialChange(from: down))
    }
}
