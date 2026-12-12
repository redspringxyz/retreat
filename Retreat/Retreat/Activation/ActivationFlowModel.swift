import Foundation
import Observation
import RetreatCore
import RetreatIPC

/// The two-screen flow for starting a Commitment: Choose → Review and begin,
/// with refusal shown inline on the review screen (ux-overhaul wireframes,
/// ADR 0004/0005/0014).
///
/// Everything the acceptance criteria call "impossible" lives here rather than
/// in the views, so it is impossible whichever surface drives the flow — the
/// window today, the menu bar tomorrow:
///
/// * an empty choice has no ``CommitmentSelection`` and so no proposal;
/// * a duration of zero or past 24 hours has no ``CommitmentDuration``;
/// * a readiness result that did not pass sends the flow to ``Step/refused``,
///   and one Retreat established too long ago stops permitting confirmation
///   until it is re-established.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
@Observable
final class ActivationFlowModel {
    /// Where the flow is. The refusal is the review screen wearing its
    /// refused state — same facts, same chrome, Try Again in place of Begin —
    /// never a separate screen (ux-overhaul wireframes).
    enum Step: Hashable, Sendable {
        case choose
        case review
        case refused(ActivationRefusal)
    }

    /// How the flow ended, for whoever presented it.
    enum Outcome: Hashable, Sendable {
        /// The Commitment started; hand off to the active status view
        /// (ticket 0010).
        case activated(DaemonStatus)
        /// A Commitment was already running, so this is a strengthen, never a
        /// second Commitment (story 30, ticket 0010).
        case alreadyActive(ActiveCommitmentStatus)
        case cancelled
    }

    /// The Website collection as it stood when the flow opened. Held for the
    /// whole flow so beat 3's preview and the request that reaches the daemon
    /// describe the same Websites the user was reading on beat 1.
    let websites: [Website]
    let groups: [Group]

    private(set) var step: Step = .choose
    var selectionDraft = ActivationSelectionDraft()
    var duration = DurationChoice()

    private(set) var readiness: ReadinessResult?
    private(set) var isCheckingReadiness = false
    private(set) var isActivating = false

    private let authority: any CommitmentAuthorityClient
    private let readinessChecker: any EnforcementReadinessChecking
    private let now: @Sendable () -> Date
    private let currentStatus: (@MainActor () -> DaemonStatus?)?
    private var checkID = 0
    private let onFinish: (Outcome) -> Void

    init(
        websites: [Website],
        groups: [Group],
        authority: any CommitmentAuthorityClient,
        readinessChecker: any EnforcementReadinessChecking,
        now: @escaping @Sendable () -> Date = { .now },
        currentStatus: (@MainActor () -> DaemonStatus?)? = nil,
        onFinish: @escaping (Outcome) -> Void = { _ in }
    ) {
        self.websites = websites
        self.groups = groups
        self.authority = authority
        self.readinessChecker = readinessChecker
        self.now = now
        self.currentStatus = currentStatus
        self.onFinish = onFinish
        // The flow opens with All Websites chosen — the common case needs no
        // clicks, and the radio shows the choice it is making. This is still a
        // *stated* choice, not empty-means-everything: the draft itself keeps
        // refusing to read an empty pick as everything (ADR 0003), so
        // unpicking the last Group returns to nothing chosen, never here.
        selectionDraft.chooseAllWebsites()
    }

    // MARK: - Screen 1 · Choose

    /// The live count the footer summary quotes.
    var resolvedWebsiteCount: Int {
        selectionDraft.resolvedWebsiteCount(in: websites)
    }

    func websiteCount(inGroup id: Group.ID) -> Int {
        websites.count { $0.groups.contains(id) }
    }

    /// Both decisions made and resolving to something blockable.
    var canReview: Bool {
        selectionDraft.selection != nil && resolvedWebsiteCount > 0
            && duration.duration != nil
    }

    /// The live footer consequence: `"8 websites · until around 4:30 PM"`, or
    /// `nil` while the choice is incomplete.
    func chooseSummary(formatter: ProjectedEndTimeFormatter) -> String? {
        guard resolvedWebsiteCount > 0, let chosen = duration.duration else { return nil }
        let endTime = ProjectedEndTime(date: now().addingTimeInterval(chosen.seconds))
        return counted(resolvedWebsiteCount, "website", "websites")
            + " · until " + formatter.text(for: endTime, asOf: now())
    }

    /// Moves to the review and immediately asks whether enforcement is ready.
    /// The two are one action because a review that could not be acted on
    /// would be a promise Retreat has not checked.
    func continueToReview() async {
        guard step == .choose, canReview else { return }
        step = .review
        await refreshReadiness()
    }

    // MARK: - Screen 2 · Review and begin

    /// The concrete Scope and duration under review — resolved now, and the
    /// very snapshot the daemon will enforce (ADR 0005). `nil` whenever the
    /// drafts are not yet a complete, non-empty choice.
    var proposal: ActivationProposal? {
        guard let selection = selectionDraft.selection, let chosen = duration.duration else {
            return nil
        }
        return ActivationProposal(
            selection: selection,
            duration: chosen,
            collectionSnapshot: websites
        )
    }

    /// The instant every projection in this flow is taken from. Surfaces read
    /// it rather than calling `Date.now` themselves, so the End Time they print
    /// and the one a test asserts come from the same clock.
    var projectedFrom: Date { now() }

    /// The End Time as projected right now. A projection, never a promise, and
    /// read through the flow's own clock so every surface — and every test —
    /// sees the same instant.
    func projectedEndTime() -> ProjectedEndTime? {
        proposal?.projectedEndTime(asOf: now())
    }

    /// The confirm beat's one-sentence restatement, built from the proposal on
    /// the same clock.
    func summary(formatter: ProjectedEndTimeFormatter) -> ActivationSummary? {
        proposal.map { ActivationSummary.describing($0, asOf: now(), formatter: formatter) }
    }

    /// What the review screen says about enforcement readiness.
    ///
    /// Three states, not two: an answer that has aged out is neither "verified"
    /// nor "being checked right now", and leaving the line blank while the
    /// forward action sits dead would be a surface that stops explaining
    /// itself.
    enum ReadinessSummary: Hashable, Sendable {
        case checking
        case ready
        case expired
    }

    /// A push can revoke a successful check while Review is still open.
    private var hasCurrentProof: Bool {
        guard let currentStatus else { return true }
        guard let status = currentStatus(), status.commitment == .idle,
              status.compatibility?.isCompatibleWithClient == true else { return false }
        return status.readiness.permitsActivation(asOf: now())
    }

    var readinessSummary: ReadinessSummary {
        if isCheckingReadiness { return .checking }
        guard hasCurrentProof, let readiness, readiness.permitsConfirmation(asOf: now()) else { return .expired }
        return .ready
    }

    /// True only with a complete proposal and a readiness result that passed
    /// and is still current. Both halves are re-read on every access, so a
    /// result going stale withdraws confirmation on its own.
    var canConfirm: Bool {
        guard proposal != nil, !isCheckingReadiness, !isActivating else { return false }
        guard let readiness else { return false }
        return hasCurrentProof && readiness.permitsConfirmation(asOf: now())
    }

    /// Whether the readiness answer has aged out and needs re-establishing.
    var isReadinessStale: Bool {
        guard let readiness else { return true }
        return !readiness.isFresh(asOf: now()) || (readiness.isReady && !hasCurrentProof)
    }

    /// Re-establishes readiness when the last answer has aged out. The review
    /// screen calls this rather than letting a stale result sit there looking
    /// current.
    func refreshReadinessIfStale() async {
        guard step == .review, isReadinessStale, !isCheckingReadiness, !isActivating else { return }
        await refreshReadiness()
    }

    private func refreshReadiness() async {
        checkID += 1
        let token = checkID
        isCheckingReadiness = true
        let outcome = await readinessChecker.checkReadiness()
        guard checkID == token else { return }
        isCheckingReadiness = false
        guard step == .review else { return }
        let answer: EnforcementReadiness = (outcome == .ready && !hasCurrentProof)
            ? .notReady(.enforcementUnproven) : outcome
        let date = answer == .ready ? currentStatus?()?.readiness.validatedAt : nil
        let result = ReadinessResult(readiness: answer, checkedAt: date ?? now())
        readiness = result
        if let refusal = result.refusal {
            step = .refused(refusal)
        }
    }

    // MARK: - Begin

    /// Starts the Commitment. Re-checks the gate rather than trusting that the
    /// view only offered the control when it was open — the press could have
    /// landed just as the readiness result aged out.
    ///
    /// When the gate has closed, the press does not silently do nothing: the
    /// flow re-establishes readiness, which either re-arms the control or
    /// refuses honestly.
    func beginCommitment() async {
        guard step == .review, let proposal else { return }
        guard canConfirm else {
            await refreshReadinessIfStale()
            return
        }

        isActivating = true
        defer { isActivating = false }

        do {
            let status = try await authority.activate(proposal.request)
            onFinish(.activated(status))
        } catch {
            let daemonError = DaemonError.mapping(error)
            switch daemonError {
            case .commitmentAlreadyActive(let active):
                onFinish(.alreadyActive(active))
            case .daemonDidNotAnswer, .daemonUnavailable:
                // The transport already checked the command ID. Never
                // turn remaining uncertainty into "nothing started".
                if let status = try? await authority.status(), status.isActive {
                    onFinish(.activated(status))
                } else {
                    step = .refused(ActivationRefusal(cause: .activationUnconfirmed))
                }
            default:
                if let refusal = ActivationRefusal(daemonError: daemonError) {
                    step = .refused(refusal)
                }
            }
        }
    }

    // MARK: - Refusal

    /// Re-runs the check. The only forward action a refusal offers.
    func retry() async {
        guard case .refused(let refusal) = step, !isCheckingReadiness else { return }
        if refusal.cause == .activationUnconfirmed {
            isCheckingReadiness = true
            let status = try? await authority.status()
            isCheckingReadiness = false
            guard case .refused = step, let status else { return }
            if status.isActive {
                onFinish(.activated(status))
                return
            }
        }
        step = .review
        await refreshReadiness()
    }

    // MARK: - Navigation

    func goBack() {
        checkID += 1
        isCheckingReadiness = false
        switch step {
        case .choose:
            break
        case .review, .refused:
            step = .choose
        }
    }

    func cancel() {
        checkID += 1
        step = .choose
        onFinish(.cancelled)
    }
}

extension ActivationFlowModel: Identifiable {
    /// Only one activation flow is ever open — Retreat permits one Commitment
    /// (ADR 0006) — so the model's own identity is identity enough for the
    /// sheet that presents it.
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}
