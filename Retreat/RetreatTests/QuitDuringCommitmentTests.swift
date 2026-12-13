import AppKit
import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// Quitting Retreat (ADR 0013, stories 56–58; Dialogs wireframe 1).
@MainActor
struct QuitDuringCommitmentTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func active(health: CommitmentHealth = .healthy) throws -> DaemonStatus {
        DaemonStatus(
            observedAt: start,
            commitment: .active(
                ActiveCommitmentStatus(
                    activatedAt: start,
                    scopeGeneration: 1,
                    scope: [try #require(Domain("reddit.com"))],
                    remainingDuration: 3600,
                    projectedEndTime: ProjectedEndTime(date: start.addingTimeInterval(3600)),
                    latestPermittedEndTime: start.addingTimeInterval(24 * 3600),
                    health: health
                )
            )
        )
    }

    // MARK: - When the confirmation appears

    @Test func quittingDuringACommitmentAsksForConfirmation() throws {
        #expect(QuitRetreat.ruling(for: try active()) == .confirmEnforcementContinues)
    }

    /// A Degraded Commitment is still a Commitment, and quitting still leaves
    /// enforcement running — so the same truth has to be stated (ADR 0018).
    @Test func aDegradedCommitmentStillAsks() throws {
        #expect(
            QuitRetreat.ruling(for: try active(health: .degraded))
                == .confirmEnforcementContinues
        )
    }

    /// Story 59: logout and ordinary restart preserve enforcement. Retreat has
    /// nothing to add there, and a modal would put it in the way of the
    /// system's own lifecycle — a quit dialog during logout can cancel the
    /// logout.
    @Test func loggingOutDuringACommitmentDoesNotAskAnything() throws {
        #expect(
            QuitRetreat.ruling(for: try active(), cause: .systemLogoutOrShutdown)
                == .quitWithoutCeremony
        )
    }

    @Test func aLogoutIsNotBlockedByTheTerminationPolicyEither() throws {
        let delegate = RetreatAppDelegate()
        delegate.currentStatus = { try? self.active() }
        delegate.terminationCause = { .systemLogoutOrShutdown }
        delegate.confirmQuit = {
            Issue.record("Logout must not raise a modal")
            return false
        }

        #expect(delegate.terminationReply() == .terminateNow)
    }

    @Test func quittingAnIdleRetreatIsUnceremonious() {
        #expect(
            QuitRetreat.ruling(for: DaemonStatus(observedAt: start, commitment: .idle))
                == .quitWithoutCeremony
        )
    }

    @Test func quittingAfterTheEndTimeIsUnceremonious() {
        #expect(
            QuitRetreat.ruling(
                for: DaemonStatus(observedAt: start, commitment: .expired(endedAt: start))
            ) == .quitWithoutCeremony
        )
    }

    /// The daemon has said nothing — it is not installed, or not answering. The
    /// dialog's whole content is a promise about a Commitment, so showing it
    /// here would be Retreat asserting something it has not been told
    /// (ui-spec §2). Quitting is never a weakening anyway.
    @Test func quittingWithNothingHeardFromTheDaemonIsUnceremonious() {
        #expect(QuitRetreat.ruling(for: nil) == .quitWithoutCeremony)
    }

    // MARK: - What the delegate does with the ruling

    @Test func anIdleQuitIsNotInterrupted() {
        let delegate = RetreatAppDelegate()
        delegate.currentStatus = { DaemonStatus(observedAt: self.start, commitment: .idle) }
        delegate.confirmQuit = {
            Issue.record("An idle quit must not ask anything")
            return true
        }

        #expect(delegate.terminationReply() == .terminateNow)
    }

    @Test func confirmingDuringACommitmentQuits() {
        let delegate = RetreatAppDelegate()
        delegate.currentStatus = { try? self.active() }
        delegate.confirmQuit = { true }

        #expect(delegate.terminationReply() == .terminateNow)
    }

    /// "Keep Open" leaves everything exactly as it was — including, of course,
    /// the Commitment, which quitting could not have touched either.
    @Test func decliningTheConfirmationKeepsRetreatOpen() {
        let delegate = RetreatAppDelegate()
        delegate.currentStatus = { try? self.active() }
        delegate.confirmQuit = { false }

        #expect(delegate.terminationReply() == .terminateCancel)
    }

    // MARK: - Copy

    /// Two sentences, and both are load-bearing: the Commitment continues to the
    /// end, and reopening shows status (ux-overhaul wireframes, Dialogs).
    @Test func theConfirmationStatesWhatSurvivesQuitting() {
        let body = QuitCopy.body(endTime: "around 4:30 PM")

        #expect(body == "Your Commitment continues in the background until around 4:30 PM. Reopen Retreat to check blocking.")
        #expect(QuitCopy.keepOpen != QuitCopy.quit)
    }

    /// When Retreat cannot name the end it says so honestly, rather than
    /// inventing a time or dropping the sentence.
    @Test func aBodyWithoutAnEndStillSaysTheCommitmentContinues() {
        let body = QuitCopy.body(endTime: nil)

        #expect(body.contains("Your Commitment continues in the background."))
    }
}
