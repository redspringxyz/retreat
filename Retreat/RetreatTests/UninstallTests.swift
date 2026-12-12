import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// The supported uninstall (ticket 0016, ADR 0001, stories 60–61).
///
/// The property under test is not "the button is hidden". It is that **nothing
/// is taken off this Mac without the daemon being asked first**, that the answer
/// is asked for again on the other side of the confirmation, and that a person
/// who is refused is told when removal becomes available rather than being left
/// to guess. The privileged half repeats the refusal as root — that is
/// `PrivilegedUninstallTests` in the package, and neither half is the whole
/// story on its own.
@MainActor
struct UninstallTests {
    // MARK: - Doubles

    final class SpyExtension: SystemExtensionDeactivating {
        var problem: String?
        private(set) var deactivations = 0
        var whileDeactivating: (() async -> Void)?

        init(problem: String? = nil) { self.problem = problem }

        func deactivate() async -> String? {
            deactivations += 1
            await whileDeactivating?()
            return problem
        }
    }

    final class SpyDaemon: DaemonUnregistering {
        var problem: String?
        private(set) var unregistrations = 0

        init(problem: String? = nil) { self.problem = problem }

        func unregister() -> String? {
            unregistrations += 1
            return problem
        }
    }

    final class SpyCollection: CollectionRemoving {
        var problem: String?
        private(set) var removals = 0

        init(problem: String? = nil) { self.problem = problem }

        func removeCollection() -> String? {
            removals += 1
            return problem
        }
    }

    /// Answers the confirmation, and records every dialog.
    final class RecordingDialogs: UninstallPresenting {
        var answer = true

        /// Runs when the confirmation is shown — the hook for "a Commitment
        /// starts while the dialog is open".
        var whileConfirming: (() -> Void)?

        private(set) var refusals: [UninstallRefusalNotice] = []
        private(set) var prompts: [UninstallPrompt] = []
        private(set) var completions: [UninstallCompletion] = []

        func refuse(_ notice: UninstallRefusalNotice) { refusals.append(notice) }

        func confirm(_ prompt: UninstallPrompt) -> Bool {
            prompts.append(prompt)
            whileConfirming?()
            return answer
        }

        func report(_ completion: UninstallCompletion) { completions.append(completion) }
    }

    /// `@MainActor` is stated rather than inherited: a nested type does not
    /// take its enclosing type's isolation, and CI's toolchain does not honour
    /// the target's default-isolation setting either.
    @MainActor
    private struct Harness {
        let authority: StubCommitmentAuthorityClient
        let systemExtension: SpyExtension
        let daemon: SpyDaemon
        let collection: SpyCollection
        let dialogs: RecordingDialogs
        let coordinator: UninstallCoordinator

        var touchedAnything: Bool {
            systemExtension.deactivations + daemon.unregistrations + collection.removals > 0
        }
    }

    private func harness(
        status: DaemonStatus = DaemonStatus(observedAt: .now, commitment: .idle),
        extensionProblem: String? = nil,
        daemonProblem: String? = nil,
        collectionProblem: String? = nil
    ) -> Harness {
        let authority = StubCommitmentAuthorityClient(currentStatus: status)
        let systemExtension = SpyExtension(problem: extensionProblem)
        let daemon = SpyDaemon(problem: daemonProblem)
        let collection = SpyCollection(problem: collectionProblem)
        let dialogs = RecordingDialogs()
        return Harness(
            authority: authority,
            systemExtension: systemExtension,
            daemon: daemon,
            collection: collection,
            dialogs: dialogs,
            coordinator: UninstallCoordinator(
                authority: authority,
                systemExtension: systemExtension,
                daemon: daemon,
                collection: collection,
                presenter: dialogs,
                bundleURL: URL(fileURLWithPath: "/Applications/Retreat.app")
            )
        )
    }

    // MARK: - The refusal (story 61)

    @Test("An uninstall during a Commitment removes nothing and names the End Time")
    func anUninstallDuringACommitmentIsRefused() async throws {
        let harness = harness(status: SampleCollection.activeStatus())

        await harness.coordinator.uninstall()

        #expect(!harness.touchedAnything)
        #expect(!harness.coordinator.didRemoveAnything)
        #expect(harness.dialogs.prompts.isEmpty, "the confirmation must not even be offered")
        let refusal = try #require(harness.dialogs.refusals.first)
        #expect(refusal.body.contains("Commitment"))
        // The honest half: it says when removal becomes available, and the
        // End Time is shown as the projection it is (ADR 0015).
        #expect(refusal.body.contains("around "))
    }

    /// A Degraded Commitment is still a Commitment being retried until its End
    /// Time (ADR 0018). Otherwise "break the verification, then uninstall"
    /// would be a two-step bypass.
    @Test("A Degraded Commitment is refused too")
    func aDegradedCommitmentIsRefused() async {
        let harness = harness(status: SampleCollection.activeStatus(health: .degraded))

        await harness.coordinator.uninstall()

        #expect(!harness.touchedAnything)
        #expect(harness.dialogs.refusals.count == 1)
    }

    @Test("A daemon that cannot be reached is refused, and says so without inventing an End Time")
    func anUnreachableDaemonIsRefused() async throws {
        let harness = harness()
        harness.authority.statusFailure = .daemonUnavailable(detail: "not installed")

        await harness.coordinator.uninstall()

        #expect(!harness.touchedAnything)
        let refusal = try #require(harness.dialogs.refusals.first)
        #expect(!refusal.body.contains("around "), "no end may be named for a Commitment unseen")
    }

    /// Issue #76's shape, in the app: the daemon took the question and answered
    /// nothing. No answer is not "no Commitment" — it refuses here exactly as an
    /// unreachable daemon does, and removes nothing.
    @Test("A daemon that never answers is refused too")
    func aDaemonThatNeverAnswersIsRefused() async throws {
        let harness = harness()
        harness.authority.statusFailure = .daemonDidNotAnswer(afterSeconds: 2)

        await harness.coordinator.uninstall()

        #expect(!harness.touchedAnything)
        let refusal = try #require(harness.dialogs.refusals.first)
        #expect(!refusal.body.contains("around "), "no end may be named for a Commitment unseen")
    }

    /// The gap a single check would leave: a dialog stays open for as long as a
    /// person takes to read it.
    @Test("A Commitment that starts while the confirmation is open still refuses")
    func aCommitmentStartedDuringTheConfirmationRefuses() async {
        let harness = harness()
        harness.dialogs.whileConfirming = { [authority = harness.authority] in
            authority.publish(SampleCollection.activeStatus())
        }

        await harness.coordinator.uninstall()

        #expect(!harness.touchedAnything)
        #expect(harness.dialogs.refusals.count == 1)
        #expect(harness.dialogs.completions.isEmpty)
    }

    // MARK: - Cancelling

    @Test("Declining the confirmation removes nothing")
    func decliningRemovesNothing() async {
        let harness = harness()
        harness.dialogs.answer = false

        await harness.coordinator.uninstall()

        #expect(!harness.touchedAnything)
        #expect(harness.dialogs.completions.isEmpty)
    }

    // MARK: - The permitted path

    @Test("With nothing running, the uninstall runs in order and guides the rest")
    func aPermittedUninstallRunsInOrder() async throws {
        let harness = harness()

        await harness.coordinator.uninstall()

        #expect(harness.systemExtension.deactivations == 1)
        #expect(harness.daemon.unregistrations == 1)
        #expect(harness.collection.removals == 1)

        let completion = try #require(harness.dialogs.completions.first)
        guard case .reserve(let id) = harness.authority.maintenanceRequests.first else {
            Issue.record("Missing uninstall reservation")
            return
        }
        #expect(
            completion.command == "sudo \"/Applications/Retreat.app/Contents/Library/Helpers/RetreatDaemon.app/Contents/MacOS/RetreatDaemon\" --uninstall --reservation \(id.uuidString)"
        )
        #expect(completion.body.contains("Trash"))
    }

    @Test("A Commitment that has ended permits the uninstall")
    func anExpiredCommitmentPermits() async {
        let harness = harness(
            status: DaemonStatus(observedAt: .now, commitment: .expired(endedAt: .now))
        )

        await harness.coordinator.uninstall()

        #expect(harness.dialogs.refusals.isEmpty)
        #expect(harness.dialogs.completions.count == 1)
    }

    /// An uninstall that claimed to be done while a component was still
    /// installed would be the same dishonesty ui-spec §2 forbids about
    /// enforcement.
    @Test("Steps macOS refused are named rather than glossed over")
    func refusedStepsAreNamed() async throws {
        let harness = harness(
            extensionProblem: "macOS didn’t accept the request",
            collectionProblem: "the folder is in use"
        )

        await harness.coordinator.uninstall()

        let outcome = try #require(harness.coordinator.lastOutcome)
        #expect(!outcome.isCompleteSoFar)
        let completion = try #require(harness.dialogs.completions.first)
        #expect(completion.title.contains("partly"))
        #expect(completion.body.contains("still installed"))
        #expect(completion.body.contains("still on this Mac"))
        #expect(completion.command.isEmpty)
        #expect(harness.daemon.unregistrations == 0)
        #expect(harness.collection.removals == 0)
    }

    @Test func failedUnregistrationRetainsCollectionAndReleasesLease() async throws {
        let h = harness(daemonProblem: "Permission denied")
        await h.coordinator.uninstall()
        #expect(h.collection.removals == 0)
        #expect(h.dialogs.completions.first?.command.isEmpty == true)
        guard case .reserve(let id) = h.authority.maintenanceRequests.first else {
            Issue.record("No lease")
            return
        }
        #expect(h.authority.maintenanceRequests.last == .finish(id))
    }

    @Test func uninstallCannotOverlapASystemPrompt() async {
        let h = harness()
        h.systemExtension.whileDeactivating = { [weak coordinator = h.coordinator] in
            await coordinator?.uninstall()
        }
        await h.coordinator.uninstall()
        #expect(h.dialogs.prompts.count == 1)
        #expect(h.systemExtension.deactivations == 1)
        #expect(h.collection.removals == 1)
    }

    @Test func failedMaintenanceReservationRemovesNothing() async {
        let h = harness()
        h.authority.maintenanceFailure = .internalFailure(detail: "Unavailable")
        await h.coordinator.uninstall()
        #expect(!h.touchedAnything)
        #expect(h.dialogs.refusals.count == 1)
    }

      // MARK: - The command handed over

    @Test("The privileged command quotes a path with spaces")
    func theCommandQuotesAwkwardPaths() {
        let command = UninstallCoordinator.privilegedCommand(
            forBundleAt: URL(fileURLWithPath: "/Users/someone/My Apps/Retreat.app")
        )

        #expect(
            command == """
                sudo "/Users/someone/My Apps/Retreat.app/Contents/Library/Helpers/RetreatDaemon.app\
                /Contents/MacOS/RetreatDaemon" --uninstall
                """
        )
    }

    @Test("The privileged command escapes a quote in the path")
    func theCommandEscapesQuotes() {
        let command = UninstallCoordinator.privilegedCommand(
            forBundleAt: URL(fileURLWithPath: "/tmp/we\"ird/Retreat.app")
        )

        #expect(command.contains("\\\"ird"))
    }
}
