import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

@MainActor
struct UpdateControllerTests {
    private let update = StagedUpdate(
        version: "1.2",
        releaseNotesURL: URL(string: "https://github.com/redspringxyz/retreat/releases")
    )

    private struct Harness {
        let authority: StubCommitmentAuthorityClient
        let driver: FakeUpdater
        let notices: RecordingUpdateNotices
        let controller: UpdateController
    }

    private func harness(
        status: DaemonStatus = DaemonStatus(observedAt: .now, commitment: .idle),
        checksAutomatically: Bool = true,
        awaitQuietMoment: @escaping @MainActor () async -> Void = {}
    ) -> Harness {
        let authority = StubCommitmentAuthorityClient(currentStatus: status)
        let driver = FakeUpdater()
        let notices = RecordingUpdateNotices()
        let controller = UpdateController(
            driver: driver,
            authority: authority,
            notices: notices,
            checksAutomatically: checksAutomatically,
            awaitQuietMoment: awaitQuietMoment
        )
        return Harness(
            authority: authority, driver: driver, notices: notices, controller: controller)
    }

    // MARK: - Staged during a Commitment, installed after it

    /// The acceptance criterion, first half: a newer version offered while a
    /// Commitment is running is downloaded and staged, and installs nothing.
    @Test("An update found during a Commitment is staged and installs nothing")
    func anUpdateFoundDuringACommitmentIsStagedAndInstallsNothing() async throws {
        let harness = harness(status: SampleCollection.activeStatus())

        await harness.driver.stageUpdate(update)

        // Downloaded and staged; nothing replaced.
        #expect(harness.driver.stagedOnDisk == update)
        #expect(harness.driver.didInstall == false)
        #expect(harness.controller.stagedUpdate == update)
        let ruling = try #require(harness.driver.rulings.last)
        guard case .deferred(.commitmentActive) = ruling else {
            Issue.record("a running Commitment must defer, got \(ruling)")
            return
        }
        // Nothing about the *check* is switched off: the point of ADR 0016 is
        // that finding and staging carry on, and only replacement waits.
        #expect(harness.driver.checksAutomatically)
    }

    /// The acceptance criterion, second half. Expiry is a status the daemon
    /// pushes, so nothing has to be running or open for the deferral to end.
    @Test("After the Commitment ends, the staged update installs once confirmed")
    func afterTheCommitmentEndsTheStagedUpdateInstalls() async throws {
        let harness = harness(status: SampleCollection.activeStatus())
        await harness.driver.stageUpdate(update)
        #expect(harness.driver.didInstall == false)

        let ended = Date.now
        let expired = DaemonStatus(observedAt: ended, commitment: .expired(endedAt: ended))
        harness.authority.publish(expired)
        harness.controller.apply(expired)

        try await pollUntil { harness.driver.didInstall }
        #expect(harness.notices.prompts.count == 1)
        #expect(try #require(harness.notices.prompts.first).title.contains("1.2"))
    }

    /// "No auto-install mid-session surprise — the user confirms." Declining
    /// leaves the update staged and installable rather than discarding it, and
    /// does not ask again on the next status push.
    @Test("Declining the post-expiry prompt installs nothing and does not nag")
    func decliningThePostExpiryPromptInstallsNothing() async throws {
        let harness = harness(status: SampleCollection.activeStatus())
        harness.notices.confirms = false
        await harness.driver.stageUpdate(update)

        let ended = Date.now
        let expired = DaemonStatus(observedAt: ended, commitment: .expired(endedAt: ended))
        harness.authority.publish(expired)
        harness.controller.apply(expired)
        try await pollUntil { harness.notices.prompts.count == 1 }

        harness.controller.apply(DaemonStatus(observedAt: .now, commitment: .idle))
        harness.controller.apply(DaemonStatus(observedAt: .now, commitment: .idle))
        try await Task.sleep(for: .milliseconds(50))

        #expect(harness.driver.didInstall == false)
        #expect(harness.notices.prompts.count == 1)
        #expect(harness.controller.stagedUpdate == update)
    }

    /// A Commitment that is merely *continuing* is not a transition, and none
    /// of its pushes may be mistaken for one.
    @Test("Pushes during the Commitment never install")
    func pushesDuringTheCommitmentNeverInstall() async throws {
        let harness = harness(status: SampleCollection.activeStatus())
        await harness.driver.stageUpdate(update)

        for _ in 0..<5 {
            harness.controller.apply(SampleCollection.activeStatus())
        }
        try await Task.sleep(for: .milliseconds(50))

        #expect(harness.driver.didInstall == false)
        #expect(harness.notices.prompts.isEmpty)
    }

    // MARK: - Failing safe

    /// The acceptance criterion: daemon unreachable defers. A client that
    /// cannot ask has not been told there is no Commitment.
    @Test("An unreachable daemon defers")
    func anUnreachableDaemonDefers() async throws {
        let harness = harness()
        harness.authority.statusFailure = .daemonUnavailable(detail: "not installed")

        await harness.driver.stageUpdate(update)

        #expect(harness.driver.didInstall == false)
        #expect(try #require(harness.driver.rulings.last) == .deferred(.enforcementStateUnknown))
        #expect(harness.controller.deferralCause == .enforcementStateUnknown)
    }

    /// The status a surface was pushed is not what the gate rules on: the
    /// daemon is asked again, over XPC, immediately before the install. A push
    /// that arrived stale — or was replayed — cannot authorize a replacement
    /// the daemon would refuse.
    @Test("A stale idle push cannot install while the daemon reports a Commitment")
    func aStaleIdlePushCannotInstall() async throws {
        let harness = harness(status: SampleCollection.activeStatus())
        await harness.driver.stageUpdate(update)

        // What the surface is handed says idle; what the daemon says, when
        // asked, is that a Commitment is running.
        harness.controller.apply(DaemonStatus(observedAt: .now, commitment: .idle))
        try await Task.sleep(for: .milliseconds(50))

        #expect(harness.driver.didInstall == false)
        #expect(harness.notices.prompts.isEmpty)
    }

    /// And the same check again *after* the confirmation, because a modal sits
    /// open for as long as a person takes to read it.
    @Test("A Commitment started while the prompt is open cancels the install")
    func aCommitmentStartedWhileThePromptIsOpenCancelsTheInstall() async throws {
        let harness = harness(status: SampleCollection.activeStatus())
        await harness.driver.stageUpdate(update)

        let ended = Date.now
        let expired = DaemonStatus(observedAt: ended, commitment: .expired(endedAt: ended))
        harness.authority.publish(expired)
        // Answering the prompt is the moment a new Commitment appears.
        harness.notices.whileConfirming = { [authority = harness.authority] in
            authority.publish(SampleCollection.activeStatus())
        }
        harness.controller.apply(expired)

        try await pollUntil { harness.notices.prompts.count == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.driver.didInstall == false)
    }

    @Test func handoffRequiresBothNewAppAndMatchingDaemon() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = UpdateHandoff(defaults: defaults, build: "4")
        let next = UpdateHandoff(defaults: defaults, build: "5")
        let id = UUID()
        original.record(id)
        #expect(original.previousReservation(for: "4") == nil)
        #expect(next.previousReservation(for: "4") == nil)
        #expect(next.previousReservation(for: "5") == id)
        next.clear(UUID())
        #expect(next.previousReservation(for: "5") == id)
        next.clear(id)
        #expect(next.previousReservation(for: "5") == nil)
    }

    @Test func interactiveOffersFollowConnectivity() {
        let h = harness()
        #expect(!h.driver.offersAllowed)
        h.controller.apply(DaemonStatus(observedAt: .now, commitment: .idle, compatibility: DaemonCompatibility()))
        #expect(h.driver.offersAllowed)
        h.controller.markDisconnected()
        #expect(!h.driver.offersAllowed)
        h.controller.apply(SampleCollection.activeStatus())
        #expect(!h.driver.offersAllowed)
    }

    @Test func failedReservationDefersAndAbortReleases() async throws {
        let h = harness()
        h.authority.maintenanceFailure = .internalFailure(detail: "Busy")
        await h.driver.stageUpdate(update)
        #expect(!h.driver.didInstall)
        h.authority.maintenanceFailure = nil
        await h.driver.stageUpdate(update)
        guard case .reserve(let id) = h.authority.maintenanceRequests.last else {
            Issue.record("Expected maintenance lease")
            return
        }
        await h.controller.installationAborted()
        #expect(h.authority.maintenanceRequests.last == .finish(id))
    }

    // MARK: - Nothing in the way when nothing is running

    /// With no Commitment, Retreat is not in the way of an install the person
    /// already chose: the ruling permits it, the driver acts on it, and
    /// Retreat adds no second dialog to the one Sparkle already showed.
    @Test("With no Commitment an accepted install is simply allowed to proceed")
    func withNoCommitmentTheUpdaterProceeds() async throws {
        let harness = harness()

        await harness.driver.stageUpdate(update, origin: .userAccepted)

        #expect(try #require(harness.driver.rulings.last) == .mayInstall)
        #expect(harness.driver.didInstall)
        #expect(harness.notices.notices.isEmpty)
        #expect(harness.notices.prompts.isEmpty)
        #expect(harness.controller.deferralCause == nil)
    }

    /// The silent path with no Commitment: Sparkle downloaded the update on
    /// its own, and its resume installs and relaunches with no further UI — so
    /// nobody may invoke it until a person says so. The gate permits, the
    /// offer asks, and only the confirmation installs.
    @Test("A silently staged update is offered, and installs only once confirmed")
    func aSilentlyStagedUpdateIsOfferedBeforeItInstalls() async throws {
        let harness = harness()

        await harness.driver.stageUpdate(update, origin: .stagedSilently)
        #expect(try #require(harness.driver.rulings.last) == .mayInstall)
        #expect(harness.driver.didInstall == false)

        try await pollUntil { harness.driver.didInstall }
        #expect(harness.notices.prompts.count == 1)
        let prompt = try #require(harness.notices.prompts.first)
        #expect(prompt.title.contains("1.2"))
        // The update never waited out a Commitment, so the prompt must not
        // claim one ended.
        #expect(prompt.body.range(of: "Commitment", options: .caseInsensitive) == nil)
        #expect(harness.notices.notices.isEmpty)
    }

    /// Declining the offer leaves the update staged and installable — and
    /// quiet: an idle Mac keeps pushing idle statuses, and none of them may
    /// re-ask a question the person just answered.
    @Test("Declining the silent-path offer installs nothing and does not nag")
    func decliningTheSilentPathOfferInstallsNothing() async throws {
        let harness = harness()
        harness.notices.confirms = false

        await harness.driver.stageUpdate(update, origin: .stagedSilently)
        try await pollUntil { harness.notices.prompts.count == 1 }

        harness.controller.apply(DaemonStatus(observedAt: .now, commitment: .idle))
        harness.controller.apply(DaemonStatus(observedAt: .now, commitment: .idle))
        try await Task.sleep(for: .milliseconds(50))

        #expect(harness.driver.didInstall == false)
        #expect(harness.notices.prompts.count == 1)
        #expect(harness.controller.stagedUpdate == update)
    }

    /// The ask-twice rule holds on this path too: a Commitment that begins
    /// while the offer sits on screen is found by the second ruling, and the
    /// resume stays held.
    @Test("A Commitment started while the silent-path offer is open cancels the install")
    func aCommitmentStartedDuringTheSilentPathOfferCancelsTheInstall() async throws {
        let harness = harness()
        harness.notices.whileConfirming = { [authority = harness.authority] in
            authority.publish(SampleCollection.activeStatus())
        }

        await harness.driver.stageUpdate(update, origin: .stagedSilently)

        try await pollUntil { harness.notices.prompts.count == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.driver.didInstall == false)
    }

    /// During a Commitment the origin makes no difference: the silent path
    /// defers exactly the way the accepted path does, with the same
    /// explanation.
    @Test("A silently staged update during a Commitment is deferred and explained")
    func aSilentlyStagedUpdateDuringACommitmentDefers() async throws {
        let harness = harness(status: SampleCollection.activeStatus())

        await harness.driver.stageUpdate(update, origin: .stagedSilently)

        #expect(harness.driver.didInstall == false)
        let ruling = try #require(harness.driver.rulings.last)
        guard case .deferred(.commitmentActive) = ruling else {
            Issue.record("a running Commitment must defer the silent path, got \(ruling)")
            return
        }
        #expect(harness.notices.notices.count == 1)
    }

    // MARK: - What the person is told

    /// `Wireframes - Dialogs.dc.html` §5: the version, the End Time, and the
    /// reason — said once per version rather than on every re-check.
    @Test("The deferral is explained once, naming the version and the End Time")
    func theDeferralIsExplainedOnce() async throws {
        let status = SampleCollection.activeStatus(remaining: 90 * 60)
        let harness = harness(status: status)

        await harness.driver.stageUpdate(update)
        await harness.driver.stageUpdate(update)

        #expect(harness.notices.notices.count == 1)
        let notice = try #require(harness.notices.notices.first)
        #expect(notice.title == UpdateCopy.deferredTitle)
        #expect(notice.body.contains("1.2"))
        guard case .active(let active) = status.commitment else {
            Issue.record("the sample is an active Commitment")
            return
        }
        let endTime = ProjectedEndTimeFormatter().text(for: active.projectedEndTime)
        #expect(notice.body.contains(endTime))
        #expect(notice.releaseNotesURL == update.releaseNotesURL)
    }

    /// A newer version is a new thing to say.
    @Test("A newer staged version is explained again")
    func aNewerStagedVersionIsExplainedAgain() async throws {
        let harness = harness(status: SampleCollection.activeStatus())

        await harness.driver.stageUpdate(update)
        await harness.driver.stageUpdate(StagedUpdate(version: "1.3"))

        #expect(harness.notices.notices.count == 2)
        #expect(try #require(harness.controller.stagedUpdate).version == "1.3")
    }

    /// The same version, deferred for a different reason, is worth saying
    /// again: the first notice could not name an End Time and the second can.
    @Test("A version first deferred blindly is explained again once the daemon answers")
    func aVersionDeferredBlindlyIsExplainedAgainWhenTheReasonChanges() async throws {
        let harness = harness(status: SampleCollection.activeStatus())
        harness.authority.statusFailure = .daemonUnavailable(detail: "not installed")
        await harness.driver.stageUpdate(update)

        harness.authority.statusFailure = nil
        await harness.driver.stageUpdate(update)

        #expect(harness.notices.notices.count == 2)
        let second = try #require(harness.notices.notices.last)
        #expect(second.body.contains("around "))
    }

    /// The end-of-Commitment dialog stays until dismissed, and nothing is
    /// allowed to interrupt the moment (ux-overhaul wireframes): the install
    /// offer waits for the quiet moment before it asks.
    @Test("The install offer waits for the quiet moment")
    func theInstallOfferWaitsForTheQuietMoment() async throws {
        let moment = QuietMoment()
        let harness = harness(
            status: SampleCollection.activeStatus(),
            awaitQuietMoment: { await moment.wait() }
        )
        await harness.driver.stageUpdate(update)

        let ended = Date.now
        let expired = DaemonStatus(observedAt: ended, commitment: .expired(endedAt: ended))
        harness.authority.publish(expired)
        harness.controller.apply(expired)

        // The moment is still on screen: no prompt may fire over it.
        try? await Task.sleep(for: .milliseconds(30))
        #expect(harness.notices.prompts.isEmpty)

        moment.arrive()

        try await pollUntil { harness.notices.prompts.count == 1 }
    }

    /// A decline is spent on the offer it answered. When the updater raises the
    /// update again — a later check, a later launch — Retreat asks again rather
    /// than sitting on an installable update in silence.
    @Test("A later offer asks again after a decline")
    func aLaterOfferAsksAgainAfterADecline() async throws {
        let harness = harness(status: SampleCollection.activeStatus())
        harness.notices.confirms = false
        await harness.driver.stageUpdate(update)

        let ended = Date.now
        let expired = DaemonStatus(observedAt: ended, commitment: .expired(endedAt: ended))
        harness.authority.publish(expired)
        harness.controller.apply(expired)
        try await pollUntil { harness.notices.prompts.count == 1 }

        // A new Commitment starts, and the updater raises the same staged
        // update again on a later check.
        harness.authority.publish(SampleCollection.activeStatus())
        harness.notices.confirms = true
        await harness.driver.stageUpdate(update)
        #expect(harness.driver.didInstall == false)

        let endedAgain = Date.now
        let expiredAgain = DaemonStatus(
            observedAt: endedAgain, commitment: .expired(endedAt: endedAgain))
        harness.authority.publish(expiredAgain)
        harness.controller.apply(expiredAgain)

        try await pollUntil { harness.driver.didInstall }
        #expect(harness.notices.prompts.count == 2)
    }

    /// When Retreat cannot see the enforcement state it must not promise an End
    /// Time it does not have — the deferral is real either way, and the reason
    /// is different.
    @Test("An unknown enforcement state is explained without promising an End Time")
    func anUnknownStateIsExplainedWithoutAnEndTime() async throws {
        let harness = harness()
        harness.authority.statusFailure = .daemonUnavailable(detail: "not installed")

        await harness.driver.stageUpdate(update)

        let notice = try #require(harness.notices.notices.first)
        #expect(notice.body.contains("1.2"))
        #expect(notice.body.contains("around ") == false)
        #expect(notice.body.contains("Commitment"))
    }

    // MARK: - Settings

    /// Ticket 0013's toggle, now reaching something. The stored preference is
    /// applied when the updater is built, so a Retreat told not to look does
    /// not look on the next launch either.
    @Test("The automatic-check preference reaches the updater")
    func theAutomaticCheckPreferenceReachesTheUpdater() {
        let off = harness(checksAutomatically: false)
        #expect(off.driver.checksAutomatically == false)

        off.controller.setChecksAutomatically(true)
        #expect(off.driver.checksAutomatically)
    }
}

// MARK: - Doubles

/// Sparkle, as far as Retreat is concerned: something that finds and stages
/// updates and then asks whether it may replace what is running.
///
/// ``stageUpdate(_:origin:)`` is the moment a `SPUUpdaterDelegate` hook asks —
/// `updater(_:shouldPostponeRelaunchForUpdate:untilInvoking:)` for
/// `.userAccepted`, `updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)`
/// for `.stagedSilently` — and the closure it hands over is that hook's
/// invocation, the only thing in Retreat that can replace a component.
@MainActor
final class FakeUpdater: UpdateDriving {
    weak var installationDecider: (any UpdateInstallationDeciding)?

    private(set) var checksAutomatically = false

    /// What the stubbed feed offered and the updater wrote to disk. Staging
    /// happens before anything is asked, and survives a refusal.
    private(set) var stagedOnDisk: StagedUpdate?

    /// Whether the resume the updater handed over was ever invoked.
    private(set) var didInstall = false

    /// Every answer the gate gave, in order.
    private(set) var rulings: [UpdateInstallationRuling] = []

    func setChecksAutomatically(_ enabled: Bool) {
        checksAutomatically = enabled
    }

    /// Manual checks asked for, and the date the last one "completed".
    private(set) var manualChecks = 0
    private(set) var lastCheckDate: Date?

    private(set) var offersAllowed = false
    func setOffersAllowed(_ allowed: Bool) { offersAllowed = allowed }

    func checkNow() {
        manualChecks += 1
        lastCheckDate = .now
    }

    func stageUpdate(
        _ update: StagedUpdate, origin: UpdateOfferOrigin = .userAccepted
    ) async {
        guard let decider = installationDecider else { return }

        // The feed offered a newer version and it has been fetched and written
        // to disk. None of that consults anything: ADR 0016 defers replacement,
        // not discovery or download.
        stagedOnDisk = update

        let install: @MainActor () -> Void = { [weak self] in self?.didInstall = true }

        let ruling = await decider.mayInstall(update, origin: origin, resuming: install)
        rulings.append(ruling)

        // What Sparkle does with the answer, on the path the person already
        // accepted: a refusal to postpone means it relaunches now; a
        // postponement means it hands the invocation over and waits to be
        // told. On the silent path the driver never invokes anything — the
        // resume is the decider's whatever the ruling says.
        if origin == .userAccepted, ruling == .mayInstall { install() }
    }
}

/// The dialogs, recorded instead of shown — the only way to keep a modal out of
/// a test process (the same device ``RetreatAppDelegate/confirmQuit`` uses).
@MainActor
final class QuietMoment {
    private var isQuiet = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Suspends until ``arrive()`` — the acknowledgment being dismissed.
    func wait() async {
        guard !isQuiet else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func arrive() {
        isQuiet = true
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume() }
    }
}

@MainActor
final class RecordingUpdateNotices: UpdateNoticePresenting {
    private(set) var notices: [DeferredUpdateNotice] = []
    private(set) var prompts: [UpdateInstallPrompt] = []

    /// What the person answers the install prompt.
    var confirms = true

    /// Something that happens while the prompt is on screen, for the races a
    /// modal makes possible.
    var whileConfirming: (@MainActor () -> Void)?

    func show(_ notice: DeferredUpdateNotice) {
        notices.append(notice)
    }

    func confirmInstallation(_ prompt: UpdateInstallPrompt) -> Bool {
        prompts.append(prompt)
        whileConfirming?()
        return confirms
    }
}
