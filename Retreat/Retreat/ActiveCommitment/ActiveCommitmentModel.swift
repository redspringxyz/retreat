import Foundation
import Observation
import RetreatCore
import RetreatIPC
import RetreatStorage

/// Everything the main window decides while a Commitment is running, kept out of
/// the views so it can be tested directly (ui-spec §9, ADR 0004/0005/0006/0015).
///
/// It is also the window's one source of truth: ``DaemonSession`` is the single
/// subscriber to the daemon's status stream and hands every status here, so the
/// status card, the collection ribbon, the collection edit hint and the Start
/// entry point all read the same ``EnforcementStatus`` and cannot disagree
/// about what is running (ui-spec §2 principle 6).
///
/// What it deliberately cannot do is as important as what it can. The only
/// commands on it are the three in ``StrengthenVerb`` — add Websites, add
/// Groups, extend the End Time — and none of them has a counterpart that stops,
/// pauses, shortens or shrinks anything. There is nothing to disable, because
/// there is nothing there (ADR 0004, ui-spec §9).
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
@Observable
final class ActiveCommitmentModel: EnforcementStatusSource {
    /// Which strengthen surface is open, if any. Two verbs, no chooser
    /// (ux-overhaul wireframes): each is one click from where it is offered.
    enum Sheet: Hashable, Identifiable, Sendable {
        case verb(StrengthenVerb)

        var id: Self { self }
    }

    // MARK: - Dependencies

    private let authority: any CommitmentAuthorityClient
    private let collection: CollectionStore
    private let normalizer: DomainNormalizer
    private let endTimeFormatter: ProjectedEndTimeFormatter
    private let clock: @Sendable () -> Date

    /// The product's whole notification surface, behind a seam (ui-spec §14).
    private let notifier: any NotificationPosting

    /// Watches the status stream for the two edges worth telling a person
    /// about. Held here because this model is the window's one subscriber, so
    /// there is exactly one thing counting crossings (ADR 0018).
    private var notificationEdges = NotificationEdges()

    private var hasRequestedNotificationAuthorization = false

    // MARK: - Live state

    /// The daemon's last word. `nil` until the first status arrives — which is
    /// not the same as "idle", so the window says nothing about enforcement
    /// until it has been told something.
    private(set) var daemonStatus: DaemonStatus?
    private(set) var isDisconnected = false
    var setupProgress = SetupProgress()
    @ObservationIgnored private var sequence = StatusSequence()

    func markDisconnected() {
        isDisconnected = true
    }

    /// The local ticker. The daemon pushes roughly once a minute (ticket 0004);
    /// this is what moves the countdown in between, always by re-projecting the
    /// last push rather than by keeping a duration of its own.
    private(set) var now: Date

    /// Set when a new status projects the End Time later without any extension
    /// having happened — the shape a shutdown leaves behind (ADR 0015, story 46).
    private(set) var projectionMovedLater = false

    /// True once the user has dismissed the expiry acknowledgment. Purely a UI
    /// beat: nothing is recorded (ADR 0011). It waits for the user — nothing
    /// dismisses the moment on their behalf (ux-overhaul wireframes).
    private(set) var hasAcknowledgedExpiry = false

    private(set) var isCommanding = false

    /// The running ticker, held so ``startCountdown(whileActive:otherwise:)``
    /// cannot begin a second one.
    private var intervals: (active: Duration, idle: Duration) = (.seconds(1), .seconds(15))
    private var countdown: Task<Void, Never>?

    /// Why the last command did not go through, in the user's words. A refused
    /// strengthening leaves the Commitment exactly as it was.
    private(set) var commandProblem: String?

    // MARK: - Presentation state

    var sheet: Sheet?

    /// Whether the status card is showing the whole Scope or the first few.
    var isShowingWholeScope = false

    private var draft = StrengtheningDraft()

    var chosenCollectionDomains: Set<Domain> { draft.chosenCollectionDomains }
    var typedWebsite: String {
        get { draft.typedWebsite }
        set { draft.typedWebsite = newValue }
    }
    var typedAddition: PendingWebsiteAddition? { draft.typedAddition }
    var typedWebsiteProblem: String? { draft.typedWebsiteProblem }
    var chosenGroups: Set<Group.ID> { draft.chosenGroups }
    var chosenExtension: ExtensionOption? {
        get { draft.chosenExtension }
        set { draft.chosenExtension = newValue }
    }

    // MARK: - Init

    init(
        authority: any CommitmentAuthorityClient,
        collection: CollectionStore,
        normalizer: DomainNormalizer = DomainNormalizer(),
        endTimeFormatter: ProjectedEndTimeFormatter = ProjectedEndTimeFormatter(),
        notifier: any NotificationPosting = InertNotificationPoster(),
        clock: @escaping @Sendable () -> Date = { .now }
    ) {
        self.notifier = notifier
        self.authority = authority
        self.collection = collection
        self.normalizer = normalizer
        self.endTimeFormatter = endTimeFormatter
        self.clock = clock
        self.now = clock()
    }

    // MARK: - Status

    /// The window's state, derived from the daemon's last word (ADR 0013).
    var status: EnforcementStatus {
        guard let daemonStatus else {
            guard setupProgress.hasCompletedSetup else { return .setupIncomplete }
            if setupProgress.hasInspected && !setupProgress.approvals.allAreApproved {
                return .needsAttention(.approvals)
            }
            return isDisconnected ? .needsAttention(.disconnected) : .connecting
        }
        if isDisconnected {
            guard case .active(let active) = daemonStatus.commitment else {
                return .needsAttention(.disconnected)
            }
            return .active(ObservedCommitment(
                status: active, observedAt: daemonStatus.observedAt,
                enforcement: .degraded(.pathUnverified)
            ))
        }
        let described = EnforcementStatus.describing(daemonStatus, asOf: now, setup: setupProgress)
        // Once the acknowledgment is done the window goes back to whatever the
        // daemon says about a Mac with no Commitment on it — which is not
        // automatically "Ready".
        if case .expired = described, hasAcknowledgedExpiry {
            return EnforcementStatus.withoutCommitment(daemonStatus, asOf: now, setup: setupProgress)
        }
        return described
    }

    var commitment: ObservedCommitment? { status.activeCommitment }

    /// What the menu bar shows, derived from this same object (ticket 0013).
    ///
    /// A property here rather than a second model, because the menu bar and the
    /// window must never disagree and the cheapest way to guarantee that is for
    /// there to be nothing to disagree *with*: one subscriber, one status, two
    /// renderings of it (ui-spec §2 principle 6, ADR 0006/0013).
    var menuBar: MenuBarPresentation {
        .describing(status, asOf: now, formatter: endTimeFormatter)
    }

    var isActive: Bool { commitment != nil }

    /// Whether the quiet end-of-Commitment moment is on screen.
    var isShowingExpiryAcknowledgment: Bool {
        if case .expired = status { return true }
        return false
    }

    // MARK: - Live updates

    /// Starts the ticker for the life of the process (ticket 0013).
    ///
    /// Idempotent, and deliberately not a window's `.task`. The menu bar shows
    /// the remaining time whether or not a window is open, so a countdown a
    /// window owned would freeze the moment the last one closed and leave the
    /// menu bar re-rendering the same minute until the daemon's next push
    /// (ui-spec §12). The app scene starts this once, beside ``DaemonSession``,
    /// for the same reason that session is not a window's either.
    func startCountdown(
        whileActive activeInterval: Duration = .seconds(1),
        otherwise idleInterval: Duration = .seconds(15)
    ) {
        guard countdown == nil else { return }
        intervals = (activeInterval, idleInterval)
        countdown = Task { [weak self] in
            await self?.runCountdown(whileActive: activeInterval, otherwise: idleInterval)
        }
    }

    /// Ends the ticker. Only tests need this — the app's ends with the process.
    func stopCountdown() {
        countdown?.cancel()
        countdown = nil
    }

    /// Moves the countdown between pushes. Nothing is asked of the daemon.
    ///
    /// A second while a Commitment is running, because that is what a countdown
    /// needs. Slower when none is, because then the clock is only keeping the
    /// readiness verdict's age honest — and a window with a long Website list
    /// should not re-evaluate once a second to learn that nothing changed.
    private func runCountdown(
        whileActive activeInterval: Duration,
        otherwise idleInterval: Duration
    ) async {
        while !Task.isCancelled {
            advanceClock(to: clock())
            try? await Task.sleep(for: isActive ? activeInterval : idleInterval)
        }
    }

    /// Asks once, for the surfaces that open before a push has arrived.
    func refresh() async {
        guard let pushed = try? await authority.status() else { return }
        apply(pushed)
    }

    func advanceClock(to instant: Date) {
        now = instant
    }

    /// Adopts one status from the daemon.
    ///
    /// The stream's entry point, and deliberately not private: it is also how a
    /// preview or a test seeds a state without standing up a daemon, using the
    /// very same path the live subscription takes rather than a second one that
    /// could drift from it.
    @discardableResult
    func apply(_ pushed: DaemonStatus) -> Bool {
        guard sequence.accepts(pushed) else { return false }
        isDisconnected = false
        if let previous = commitment, case .active(let incoming) = pushed.commitment {
            let observed = ObservedCommitment(status: incoming, observedAt: pushed.observedAt)
            if observed.projectionMovedLater(than: previous) {
                projectionMovedLater = true
            }
        }
        if case .expired = pushed.commitment {} else {
            hasAcknowledgedExpiry = false
        }
        // A strengthen sheet is about the running Commitment; when the push
        // says none is running, the sheet's subject is gone and it goes with
        // it — the expiry dialog must not stack on a sheet about nothing.
        if case .active = pushed.commitment {} else {
            sheet = nil
        }

        // Before adopting the new status, while the previous one is still what
        // `isActive` reports: arming a Commitment is the first moment a
        // notification could matter, and therefore the moment to ask.
        if !isActive, pushed.isActive { requestNotificationAuthorization() }

        for notification in notificationEdges.notifications(for: pushed) {
            notifier.post(notification)
        }

        let cadenceChanged = isActive != pushed.isActive
        daemonStatus = pushed
        if countdown != nil && cadenceChanged {
            stopCountdown()
            startCountdown(whileActive: intervals.active, otherwise: intervals.idle)
        }
        advanceClock(to: pushed.statusRevision == nil ? max(now, pushed.observedAt) : pushed.observedAt)
        return true
    }

    /// Asked for at first arm rather than at first launch.
    ///
    /// A permission prompt on launch asks a stranger to agree to messages from
    /// something they have not used yet, and Retreat would have nothing to send:
    /// the only notifications that exist belong to a running Commitment. Asking
    /// when one is armed puts the request next to the thing it is for — and a
    /// person who declines still loses nothing structural, because the window
    /// and the menu bar carry the same truth (ADR 0013, ui-spec §14).
    private func requestNotificationAuthorization() {
        guard !hasRequestedNotificationAuthorization else { return }
        hasRequestedNotificationAuthorization = true
        notifier.requestAuthorizationIfNeeded()
    }

    func dismissProjectionExplanation() {
        projectionMovedLater = false
    }

    // MARK: - Status card

    /// The firm number: running time left, re-projected locally from the last
    /// push (ADR 0015).
    var remainingDuration: TimeInterval {
        commitment?.remainingDuration(asOf: now) ?? 0
    }

    var remainingText: String { RemainingDurationText.text(for: remainingDuration) }

    var remainingSpoken: String { RemainingDurationText.spoken(for: remainingDuration) }

    var projectedEndTime: ProjectedEndTime? {
        commitment?.projectedEndTime(asOf: now)
    }

    /// `"around 4:30 PM"`. The powered-off caveat lives behind the one ⓘ
    /// beside it.
    var endTimeText: String? {
        projectedEndTime.map { endTimeFormatter.text(for: $0, asOf: now) }
    }

    /// The header line beside the countdown: `"remaining · ends around 4:30 PM"`.
    var remainingDetail: String? {
        endTimeText.map { ActiveCommitmentCopy.remainingDetail(ends: $0) }
    }

    /// When this Commitment originally started — the instant the 24-hour
    /// boundary is anchored to. A fact, so it carries no tilde.
    var startedText: String? {
        commitment.map { endTimeFormatter.text(forInstant: $0.activatedAt, asOf: now) }
    }

    /// The far edge of the 24-hour boundary — the Extend dialog's fact.
    ///
    /// The elapsed-time cap is fixed. Its calendar projection may move.
    var boundaryText: String? {
        commitment.map {
            endTimeFormatter.text(forInstant: $0.latestPermittedEndTime, asOf: now)
        }
    }

    var scopeDomains: [Domain] { commitment?.orderedDomains ?? [] }

    /// The first handful of the blocked list, until the user asks for the rest.
    var visibleScopeDomains: [Domain] {
        isShowingWholeScope ? scopeDomains : Array(scopeDomains.prefix(6))
    }

    var hiddenScopeCount: Int { max(0, scopeDomains.count - visibleScopeDomains.count) }

    /// The Degraded treatment to render, or `nil` when Retreat can verify what
    /// it is doing. Covers both shapes: a Degraded Commitment, and the fail-open
    /// case where nothing is running and nothing is being blocked (ADR 0018).
    var degradedPresentation: DegradedPresentation? {
        guard isDisconnected, isActive else { return status.degradedPresentation }
        return DegradedPresentation(
            reason: nil, subject: .commitment, label: "Degraded",
            headline: "Reconnecting to background protection",
            detail: "Showing the last known Commitment. Retreat can’t verify blocking right now.",
            hint: nil, claimsEnforcementIsInEffect: false
        )
    }

    var isDegraded: Bool { status.isDegraded }

    var healthBadge: String {
        degradedPresentation?.headline ?? ActiveCommitmentCopy.healthyBadge
    }

    // MARK: - Opening a strengthen surface

    /// Where a start entry point goes while a Commitment is running (ADR 0006,
    /// story 30). There is no second-Commitment path to route to; adding
    /// websites is what "start" means with one already running.
    func presentStrengthen() {
        present(.addWebsites)
    }

    func present(_ verb: StrengthenVerb) {
        guard isActive else { return }
        resetDrafts()
        sheet = .verb(verb)
    }

    func dismissSheet() {
        sheet = nil
        resetDrafts()
    }

    private func resetDrafts() {
        draft = StrengtheningDraft()
        commandProblem = nil
    }

    // MARK: - Add Websites

    /// The Websites in the collection the Scope does not already cover.
    ///
    /// Coverage is hierarchical, so a collection holding `old.reddit.com` while
    /// the Scope holds `reddit.com` offers nothing: it is already blocked.
    var websitesAvailableToAdd: [Website] {
        guard let scope = commitment?.scope else { return [] }
        return collection.websites
            .filter { !scope.covers($0.domain) }
            .sorted { $0.domain.name < $1.domain.name }
    }

    func isChosen(_ domain: Domain) -> Bool { chosenCollectionDomains.contains(domain) }

    func toggleCollectionWebsite(_ domain: Domain) {
        if chosenCollectionDomains.contains(domain) {
            draft.chosenCollectionDomains.remove(domain)
        } else {
            draft.chosenCollectionDomains.insert(domain)
        }
    }

    /// Normalizes what the user typed and shows it, without adding anything
    /// yet — the same visible-normalization rule the collection follows
    /// (ADR 0002, stories 5–6).
    func resolveTypedWebsite() {
        let input = typedWebsite.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.typedWebsiteProblem = nil
        draft.typedAddition = nil
        guard !input.isEmpty else { return }

        let normalization: DomainNormalizationResult
        do {
            normalization = try normalizer.normalize(input)
        } catch let error as DomainNormalizationError {
            draft.typedWebsiteProblem = AddWebsiteErrorCopy.message(for: error)
            return
        } catch {
            draft.typedWebsiteProblem = AddWebsiteErrorCopy.message(for: .invalidHostname(input))
            return
        }

        let addition = PendingWebsiteAddition(
            input: input,
            normalization: normalization,
            existingDomains: Set(collection.websites.map(\.domain))
        )
        draft.typedAddition = addition
        noteTypedAdditionIfAlreadyInScope()
    }

    /// Picks the registrable domain or the narrower subdomain the input named.
    /// Retreat never silently broadens or narrows (ADR 0002).
    func chooseTypedSubdomain(_ choice: SubdomainChoice) {
        draft.typedAddition?.choice = choice
        noteTypedAdditionIfAlreadyInScope()
    }

    func clearTypedWebsite() {
        typedWebsite = ""
        draft.typedAddition = nil
        draft.typedWebsiteProblem = nil
    }

    private func noteTypedAdditionIfAlreadyInScope() {
        guard let resolved = typedAddition?.resolvedDomain, let scope = commitment?.scope else {
            return
        }
        draft.typedWebsiteProblem =
            scope.covers(resolved) ? ActiveCommitmentCopy.alreadyBlocked(resolved) : nil
    }

    // MARK: - Groups, inside the sheet

    func isGroupChosen(_ id: Group.ID) -> Bool { chosenGroups.contains(id) }

    func toggleGroup(_ id: Group.ID) {
        if chosenGroups.contains(id) {
            draft.chosenGroups.remove(id)
        } else {
            draft.chosenGroups.insert(id)
        }
    }

    /// The websites the checked groups resolve to **right now** (story 37) —
    /// later collection edits still can't change what's running (ADR 0005).
    var pendingWebsiteAdditions: [Domain] {
        guard let scope = commitment?.scope else { return [] }
        return draft.additions(in: collection.websites, beyond: scope)
    }

    var canConfirmAddWebsites: Bool {
        !isDisconnected && !isCommanding && !pendingWebsiteAdditions.isEmpty
    }

    /// Adds Websites to the running Scope, then saves any newly entered one to
    /// the collection so it can be reused later.
    ///
    /// ui-spec §9 offers "a new or existing Website" here, and a *new* one that
    /// vanished at the End Time would not really have been added to Retreat —
    /// so it joins the collection too, and the dialog says so before the user
    /// confirms. The collection is only touched once the daemon has accepted:
    /// a refused strengthening must leave everything as it was.
    func confirmAddWebsites() async {
        let additions = pendingWebsiteAdditions
        guard !additions.isEmpty else { return }

        let accepted = await perform {
            try await self.authority.strengthen(.websites(Set(additions)))
        }
        guard accepted else { return }

        if let typed = typedAddition?.resolvedDomain, collection.website(for: typed) == nil {
            _ = collection.addWebsite(domain: typed)
        }
        dismissSheet()
    }

    var groups: [Group] { collection.groups }

    func websiteCount(inGroup id: Group.ID) -> Int {
        collection.websites.count { $0.groups.contains(id) }
    }

    // MARK: - Extend

    /// The amounts still inside the original 24-hour boundary.
    ///
    /// Empty means there is no End Time left to add — the surface then says why
    /// rather than showing nothing (ui-spec §9).
    var extensionOptions: [ExtensionOption] {
        guard let commitment else { return [] }
        return ExtensionOption.available(within: commitment.maximumExtension(asOf: now))
    }

    /// Whether an offered amount still fits inside the boundary. Offered-but-
    /// outside options are disabled, so the boundary is visible as a fact
    /// rather than narrated (ux-overhaul wireframes).
    func isExtensionAvailable(_ option: ExtensionOption) -> Bool {
        extensionOptions.contains(option)
    }

    /// At the limit the button row is replaced by one sentence, or `nil` while
    /// there is still something to add.
    var extensionUnavailableReason: String? {
        guard commitment != nil, extensionOptions.isEmpty else { return nil }
        return ActiveCommitmentCopy.boundaryReached
    }

    /// The Extend dialog's fact line: when this started, and how far it can
    /// run at most. Both are facts, so neither says "around" (ADR 0004).
    var extendLead: String? {
        guard let commitment else { return nil }
        return ActiveCommitmentCopy.extendLead(
            started: endTimeFormatter.text(forInstant: commitment.activatedAt, asOf: now),
            boundary: endTimeFormatter.text(
                forInstant: commitment.latestPermittedEndTime,
                asOf: now
            )
        )
    }

    func choose(_ option: ExtensionOption) {
        chosenExtension = option
    }

    /// Where the End Time would land. Always later than the current projection:
    /// every ``ExtensionOption`` is strictly positive.
    var projectedEndTimeAfterExtension: ProjectedEndTime? {
        guard let commitment, let chosen = chosenExtension else { return nil }
        return ProjectedEndTime(
            date: commitment.projectedEndTime(asOf: now).date
                .addingTimeInterval(chosen.additionalSeconds)
        )
    }

    var endTimeAfterExtensionText: String? {
        projectedEndTimeAfterExtension.map { endTimeFormatter.text(for: $0, asOf: now) }
    }

    var canConfirmExtension: Bool {
        !isDisconnected && !isCommanding && projectedEndTimeAfterExtension != nil
    }

    /// Moves the End Time later.
    ///
    /// Check the projected limit locally. The daemon checks it again using
    /// the remaining elapsed-time budget at the instant of acceptance.
    func confirmExtension() async {
        guard let commitment, let target = projectedEndTimeAfterExtension else { return }

        switch commitment.boundary.rulingForExtension(
            from: commitment.projectedEndTime(asOf: now),
            to: target
        ) {
        case .permitted:
            break
        case .exceedsOriginalBoundary(let latest):
            commandProblem = ActiveCommitmentCopy.problem(
                for: .extensionExceedsActivationBoundary(latestPermittedEndTime: latest)
            )
            return
        case .doesNotStrengthen:
            commandProblem = ActiveCommitmentCopy.problem(
                for: .extensionDoesNotStrengthen(
                    currentEndTime: commitment.projectedEndTime(asOf: now)
                )
            )
            return
        }

        let accepted = await perform { try await self.authority.extend(to: target) }
        if accepted { dismissSheet() }
    }

    // MARK: - Expiry

    /// Dismisses the quiet acknowledgment. Nothing is kept: no summary, no
    /// streak, no "hours saved" (ADR 0011). It waits until dismissed — the
    /// moment is the user's to close (ux-overhaul wireframes).
    ///
    /// The daemon is told, because the daemon is where the expired tombstone
    /// lives: without this, dismissal was an app-side opinion, the authority
    /// kept reporting the expired Commitment forever, and every relaunch —
    /// however long after the End Time — opened on "Your Commitment ended"
    /// again. The local flag still flips first, so the dialog leaves the
    /// screen without waiting on a round trip; the daemon's answering push is
    /// what makes the dismissal outlast this process.
    func acknowledgeExpiry() {
        hasAcknowledgedExpiry = true
        Task {
            // Best effort: a daemon that cannot be reached leaves the local
            // dismissal in force for this run, and the next launch shows the
            // moment again — the same behaviour as never having called.
            guard let acknowledged = try? await authority.acknowledgeExpiry() else { return }
            apply(acknowledged)
        }
    }

    // MARK: - Commands

    /// Runs one authority command, adopting the status it returns.
    ///
    /// Every command here is a strengthening. There is no path through this
    /// method that could make a Commitment weaker, and a failure leaves the
    /// Commitment untouched — the daemon either accepted the stricter state or
    /// nothing happened at all.
    private func perform(
        _ command: @Sendable () async throws -> DaemonStatus
    ) async -> Bool {
        guard !isCommanding, !isDisconnected else { return false }
        isCommanding = true
        commandProblem = nil
        defer { isCommanding = false }

        do {
            apply(try await command())
            return true
        } catch {
            commandProblem = ActiveCommitmentCopy.problem(for: DaemonError.mapping(error))
            return false
        }
    }
}
