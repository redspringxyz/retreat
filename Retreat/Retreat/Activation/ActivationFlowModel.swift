import Foundation
import Observation
import RetreatCore
import RetreatIPC

/// The four-beat flow for starting a Commitment: What → How long → Preview →
/// Confirm, plus the refusal it terminates in when enforcement readiness does
/// not pass (ui-spec §8, ADR 0004/0005/0014, App Map decision #1).
///
/// Everything the acceptance criteria call "impossible" lives here rather than
/// in the views, so it is impossible whichever surface drives the flow — the
/// window today, the menu bar (ticket 0013) tomorrow:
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
    /// Where the flow is. The refusal is a step, not a modal over one: there is
    /// no beat behind it still holding a live Confirm.
    enum Step: Hashable, Sendable {
        case chooseWhat
        case chooseDuration
        case preview
        case confirm
        case refused(ActivationRefusal)

        /// 1…4 for the progress rail; `nil` for the refusal, which is not a
        /// beat on the way to anything.
        var beatNumber: Int? {
            switch self {
            case .chooseWhat: 1
            case .chooseDuration: 2
            case .preview: 3
            case .confirm: 4
            case .refused: nil
            }
        }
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

    private(set) var step: Step = .chooseWhat
    var selectionDraft = ActivationSelectionDraft()
    var duration = DurationChoice()

    private(set) var readiness: ReadinessResult?
    private(set) var isCheckingReadiness = false
    private(set) var isActivating = false

    private let authority: any CommitmentAuthorityClient
    private let readinessChecker: any EnforcementReadinessChecking
    private let now: @Sendable () -> Date
    private let onFinish: (Outcome) -> Void

    init(
        websites: [Website],
        groups: [Group],
        authority: any CommitmentAuthorityClient,
        readinessChecker: any EnforcementReadinessChecking,
        now: @escaping @Sendable () -> Date = { .now },
        onFinish: @escaping (Outcome) -> Void = { _ in }
    ) {
        self.websites = websites
        self.groups = groups
        self.authority = authority
        self.readinessChecker = readinessChecker
        self.now = now
        self.onFinish = onFinish
    }

    // MARK: - Beat 1 · What

    /// The live count beat 1 shows beside the choice.
    var resolvedWebsiteCount: Int {
        selectionDraft.resolvedWebsiteCount(in: websites)
    }

    func websiteCount(inGroup id: Group.ID) -> Int {
        websites.count { $0.groups.contains(id) }
    }

    var canContinueFromWhat: Bool {
        selectionDraft.selection != nil && resolvedWebsiteCount > 0
    }

    /// Why beat 1 cannot continue, when the reason is worth saying. Choosing
    /// nothing needs no sentence — the button is simply not live yet — but a
    /// choice that resolves to no Websites would otherwise look like a bug.
    var whatBeatProblem: String? {
        guard selectionDraft.selection != nil, resolvedWebsiteCount == 0 else { return nil }
        return selectionDraft.choosesAllWebsites
            ? "Your collection has no Websites yet."
            : "The Groups you chose don’t contain any Websites yet."
    }

    func continueFromWhat() {
        guard step == .chooseWhat, canContinueFromWhat else { return }
        step = .chooseDuration
    }

    // MARK: - Beat 2 · How long

    var canContinueFromDuration: Bool {
        duration.duration != nil
    }

    /// Moves to the preview and immediately asks whether enforcement is ready.
    /// The two are one action because a preview that could not be acted on
    /// would be a promise Retreat has not checked.
    func continueFromDuration() async {
        guard step == .chooseDuration, canContinueFromDuration else { return }
        step = .preview
        await refreshReadiness()
    }

    // MARK: - Beat 3 · Preview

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

    /// What the preview and confirm beats say about enforcement readiness.
    ///
    /// Three states, not two: an answer that has aged out is neither "verified"
    /// nor "being checked right now", and leaving the line blank while the
    /// forward action sits dead would be the one thing ui-spec §2 forbids —
    /// a surface that stops explaining itself.
    enum ReadinessSummary: Hashable, Sendable {
        case checking
        case ready
        case expired
    }

    var readinessSummary: ReadinessSummary {
        if isCheckingReadiness { return .checking }
        guard let readiness, readiness.permitsConfirmation(asOf: now()) else { return .expired }
        return .ready
    }

    /// True only with a complete proposal and a readiness result that passed
    /// and is still current. Both halves are re-read on every access, so a
    /// result going stale withdraws confirmation on its own.
    var canConfirm: Bool {
        guard proposal != nil, !isCheckingReadiness, !isActivating else { return false }
        guard let readiness else { return false }
        return readiness.permitsConfirmation(asOf: now())
    }

    /// Whether the readiness answer has aged out and needs re-establishing.
    var isReadinessStale: Bool {
        guard let readiness else { return true }
        return !readiness.isFresh(asOf: now())
    }

    func continueToConfirm() {
        guard step == .preview, canConfirm else { return }
        step = .confirm
    }

    /// Re-establishes readiness when the last answer has aged out. The preview
    /// and confirm beats call this rather than letting a stale result sit
    /// there looking current.
    func refreshReadinessIfStale() async {
        guard isReadinessStale, !isCheckingReadiness, !isActivating else { return }
        await refreshReadiness()
    }

    private func refreshReadiness() async {
        isCheckingReadiness = true
        let outcome = await readinessChecker.checkReadiness()
        isCheckingReadiness = false

        let result = ReadinessResult(readiness: outcome, checkedAt: now())
        readiness = result
        if let refusal = result.refusal {
            step = .refused(refusal)
        }
    }

    // MARK: - Beat 4 · Confirm

    /// Starts the Commitment. Re-checks the gate rather than trusting that the
    /// view only offered the control when it was open — the hold could have
    /// begun before the readiness result aged out.
    ///
    /// When the gate has closed, the hold does not silently do nothing: the
    /// flow re-establishes readiness, which either re-arms the control or
    /// refuses honestly.
    func beginCommitment() async {
        guard step == .confirm, let proposal else { return }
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
            if case .commitmentAlreadyActive(let active) = daemonError {
                onFinish(.alreadyActive(active))
            } else if let refusal = ActivationRefusal(daemonError: daemonError) {
                step = .refused(refusal)
            }
        }
    }

    // MARK: - Refusal

    /// Re-runs the check. The only action a refusal offers.
    func retry() async {
        guard case .refused = step else { return }
        step = .preview
        await refreshReadiness()
    }

    // MARK: - Navigation

    func goBack() {
        switch step {
        case .chooseWhat, .refused:
            break
        case .chooseDuration:
            step = .chooseWhat
        case .preview:
            step = .chooseDuration
        case .confirm:
            step = .preview
        }
    }

    func cancel() {
        onFinish(.cancelled)
    }
}

extension ActivationFlowModel: Identifiable {
    /// Only one activation flow is ever open — Retreat permits one Commitment
    /// (ADR 0006) — so the model's own identity is identity enough for the
    /// sheet that presents it.
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}
