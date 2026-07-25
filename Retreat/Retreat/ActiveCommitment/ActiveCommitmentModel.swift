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
    /// Which strengthen surface is open, if any.
    enum Sheet: Hashable, Identifiable, Sendable {
        /// The three verbs, offered together. Where a start entry point lands
        /// while a Commitment is running (ADR 0006, story 30).
        case chooser
        case verb(StrengthenVerb)

        var id: Self { self }
    }

    /// How long the quiet expiry acknowledgment stays before Retreat returns to
    /// Idle on its own (App Map decision #7).
    ///
    /// `nonisolated` so it can be a default argument: this type is
    /// `@MainActor`, and a default argument is evaluated in the caller's
    /// context, which need not be.
    nonisolated static let expiryAutoReturnInterval: Duration = .seconds(8)

    // MARK: - Dependencies

    private let authority: any CommitmentAuthorityClient
    private let collection: CollectionStore
    private let normalizer: DomainNormalizer
    private let endTimeFormatter: ProjectedEndTimeFormatter
    private let expiryAutoReturn: Duration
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

    /// The local ticker. The daemon pushes roughly once a minute (ticket 0004);
    /// this is what moves the countdown in between, always by re-projecting the
    /// last push rather than by keeping a duration of its own.
    private(set) var now: Date

    /// Set when a new status projects the End Time later without any extension
    /// having happened — the shape a shutdown leaves behind (ADR 0015, story 46).
    private(set) var projectionMovedLater = false

    /// True once the user has dismissed the expiry acknowledgment, or it has
    /// timed out. Purely a UI beat: nothing is recorded (ADR 0011).
    private(set) var hasAcknowledgedExpiry = false

    private(set) var isCommanding = false

    /// The running ticker, held so ``startCountdown(whileActive:otherwise:)``
    /// cannot begin a second one.
    private var countdown: Task<Void, Never>?

    /// The pending end of the quiet expiry beat, held for the same reason.
    private var expiryReturn: Task<Void, Never>?

    /// Why the last command did not go through, in the user's words. A refused
    /// strengthening leaves the Commitment exactly as it was.
    private(set) var commandProblem: String?

    // MARK: - Presentation state

    var sheet: Sheet?

    /// Whether the status card is showing the whole Scope or the first few.
    var isShowingWholeScope = false

    // MARK: - Add Websites draft

    /// Websites picked from the collection.
    private(set) var chosenCollectionDomains: Set<Domain> = []

    var typedWebsite = ""

    /// The typed Website, normalized and shown before it counts for anything
    /// (ADR 0002). At most one at a time, so the transformation on screen is
    /// always the one about to be added.
    private(set) var typedAddition: PendingWebsiteAddition?

    private(set) var typedWebsiteProblem: String?

    // MARK: - Add Groups draft

    /// Reused from the activation flow on purpose: choosing Groups (or the
    /// explicit All Websites) means the same thing when strengthening as it does
    /// when starting, including union semantics and the impossibility of an
    /// empty choice (ADR 0003).
    var groupSelection = ActivationSelectionDraft()

    // MARK: - Extend draft

    var chosenExtension: ExtensionOption?

    // MARK: - Init

    init(
        authority: any CommitmentAuthorityClient,
        collection: CollectionStore,
        normalizer: DomainNormalizer = DomainNormalizer(),
        endTimeFormatter: ProjectedEndTimeFormatter = ProjectedEndTimeFormatter(),
        notifier: any NotificationPosting = InertNotificationPoster(),
        expiryAutoReturn: Duration = ActiveCommitmentModel.expiryAutoReturnInterval,
        clock: @escaping @Sendable () -> Date = { .now }
    ) {
        self.notifier = notifier
        self.authority = authority
        self.collection = collection
        self.normalizer = normalizer
        self.endTimeFormatter = endTimeFormatter
        self.expiryAutoReturn = expiryAutoReturn
        self.clock = clock
        self.now = clock()
    }

    // MARK: - Status

    /// The window's state, derived from the daemon's last word (ADR 0013).
    var status: EnforcementStatus {
        guard let daemonStatus else { return .setupIncomplete }
        let described = EnforcementStatus.describing(daemonStatus, asOf: now)
        // Once the acknowledgment is done the window goes back to whatever the
        // daemon says about a Mac with no Commitment on it — which is not
        // automatically "Ready".
        if case .expired = described, hasAcknowledgedExpiry {
            return EnforcementStatus.withoutCommitment(daemonStatus, asOf: now)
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
    func apply(_ pushed: DaemonStatus) {
        if let previous = commitment, case .active(let incoming) = pushed.commitment {
            let observed = ObservedCommitment(status: incoming, observedAt: pushed.observedAt)
            if observed.projectionMovedLater(than: previous) {
                projectionMovedLater = true
            }
        }
        if case .expired = pushed.commitment {} else {
            hasAcknowledgedExpiry = false
        }

        // Before adopting the new status, while the previous one is still what
        // `isActive` reports: arming a Commitment is the first moment a
        // notification could matter, and therefore the moment to ask.
        if !isActive, pushed.isActive { requestNotificationAuthorization() }

        for notification in notificationEdges.notifications(for: pushed) {
            notifier.post(notification)
        }

        daemonStatus = pushed
        advanceClock(to: max(now, pushed.observedAt))
        scheduleReturnToIdleIfExpired(pushed)
    }

    /// Closes the quiet expiry beat on a timer, wherever it is being shown.
    ///
    /// Owned here rather than by the status card, because the card is not the
    /// only surface that shows it: the menu bar reflects expiry too, and it can
    /// be the *only* thing on screen (App Map decision #7, menu-bar matrix row).
    /// A beat that ended only when somebody opened a window and pressed Done
    /// would leave a menu bar announcing a Commitment that finished hours ago.
    private func scheduleReturnToIdleIfExpired(_ pushed: DaemonStatus) {
        guard case .expired = pushed.commitment else {
            expiryReturn?.cancel()
            expiryReturn = nil
            return
        }
        // Held after it finishes rather than cleared, because a finished beat
        // is a beat that has already happened: further expired pushes describe
        // the same ended Commitment and must not restart it. A push that is not
        // expired — a new Commitment — clears it above.
        guard expiryReturn == nil else { return }
        expiryReturn = Task { [weak self, expiryAutoReturn] in
            await self?.returnToIdleAfterExpiry(after: expiryAutoReturn)
        }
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

    /// `"~4:30 PM"`. Always accompanied by the projected qualifier and the
    /// powered-off explanation (App Map decision #3).
    var endTimeText: String? {
        projectedEndTime.map { endTimeFormatter.text(for: $0, asOf: now) }
    }

    /// When this Commitment originally started — the instant the 24-hour
    /// boundary is anchored to. A fact, so it carries no tilde.
    var startedText: String? {
        commitment.map { endTimeFormatter.text(forInstant: $0.activatedAt, asOf: now) }
    }

    /// The far edge of the 24-hour boundary, or the reason there is no further
    /// End Time to reach.
    ///
    /// Also a fact rather than a projection: the boundary is fixed at
    /// activation and cannot move, whatever happens to the End Time inside it
    /// (ADR 0004).
    var boundaryText: String? {
        guard let commitment else { return nil }
        guard !extensionOptions.isEmpty else { return ActiveCommitmentCopy.boundaryReachedShort }
        return endTimeFormatter.text(forInstant: commitment.latestPermittedEndTime, asOf: now)
    }

    var scopeDomains: [Domain] { commitment?.orderedDomains ?? [] }

    /// The first handful of the Scope, until the user asks for the rest.
    var visibleScopeDomains: [Domain] {
        isShowingWholeScope ? scopeDomains : Array(scopeDomains.prefix(6))
    }

    var hiddenScopeCount: Int { max(0, scopeDomains.count - visibleScopeDomains.count) }

    /// The Degraded treatment to render, or `nil` when Retreat can verify what
    /// it is doing. Covers both shapes: a Degraded Commitment, and the fail-open
    /// case where nothing is running and nothing is being blocked (ADR 0018).
    var degradedPresentation: DegradedPresentation? { status.degradedPresentation }

    var isDegraded: Bool { status.isDegraded }

    /// What to call the Scope. A Commitment that has failed open is not making
    /// those Websites unavailable, and the heading may not say it is
    /// (ADR 0018).
    var scopeHeading: String {
        guard let degraded = degradedPresentation, !degraded.claimsEnforcementIsInEffect else {
            return ActiveCommitmentCopy.scopeHeading
        }
        return DegradedCopy.scopeHeadingWhileNotBlocking
    }

    var healthBadge: String {
        degradedPresentation?.headline ?? ActiveCommitmentCopy.healthyBadge
    }

    var healthDetail: String {
        degradedPresentation?.detail ?? ActiveCommitmentCopy.healthyDetail
    }

    // MARK: - Opening a strengthen surface

    /// Where every start entry point goes while a Commitment is running
    /// (ADR 0006, story 30). There is no second-Commitment path to route to.
    func presentStrengthenChooser() {
        guard isActive else { return }
        resetDrafts()
        sheet = .chooser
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
        chosenCollectionDomains = []
        typedWebsite = ""
        typedAddition = nil
        typedWebsiteProblem = nil
        groupSelection = ActivationSelectionDraft()
        chosenExtension = nil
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
            chosenCollectionDomains.remove(domain)
        } else {
            chosenCollectionDomains.insert(domain)
        }
    }

    /// Normalizes what the user typed and shows it, without adding anything
    /// yet — the same visible-normalization rule the collection follows
    /// (ADR 0002, stories 5–6).
    func resolveTypedWebsite() {
        let input = typedWebsite.trimmingCharacters(in: .whitespacesAndNewlines)
        typedWebsiteProblem = nil
        typedAddition = nil
        guard !input.isEmpty else { return }

        let normalization: DomainNormalizationResult
        do {
            normalization = try normalizer.normalize(input)
        } catch let error as DomainNormalizationError {
            typedWebsiteProblem = AddWebsiteErrorCopy.message(for: error)
            return
        } catch {
            typedWebsiteProblem = AddWebsiteErrorCopy.message(for: .invalidHostname(input))
            return
        }

        let addition = PendingWebsiteAddition(
            input: input,
            normalization: normalization,
            existingDomains: Set(collection.websites.map(\.domain))
        )
        typedAddition = addition
        noteTypedAdditionIfAlreadyInScope()
    }

    /// Picks the registrable domain or the narrower subdomain the input named.
    /// Retreat never silently broadens or narrows (ADR 0002).
    func chooseTypedSubdomain(_ choice: SubdomainChoice) {
        typedAddition?.choice = choice
        noteTypedAdditionIfAlreadyInScope()
    }

    func clearTypedWebsite() {
        typedWebsite = ""
        typedAddition = nil
        typedWebsiteProblem = nil
    }

    private func noteTypedAdditionIfAlreadyInScope() {
        guard let resolved = typedAddition?.resolvedDomain, let scope = commitment?.scope else {
            return
        }
        typedWebsiteProblem =
            scope.covers(resolved) ? ActiveCommitmentCopy.alreadyInScope(resolved) : nil
    }

    /// Everything the Add Websites dialog would send: the picked Websites plus
    /// the typed one, minus anything the Scope already covers.
    var pendingWebsiteAdditions: [Domain] {
        guard let scope = commitment?.scope else { return [] }
        var domains = chosenCollectionDomains
        if let typed = typedAddition?.resolvedDomain { domains.insert(typed) }
        return domains
            .filter { !scope.covers($0) }
            .sorted { $0.name < $1.name }
    }

    var canConfirmAddWebsites: Bool {
        !isCommanding && !pendingWebsiteAdditions.isEmpty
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

    // MARK: - Add Groups

    /// The concrete Websites the chosen Groups resolve to **right now**, split
    /// into what would join the Scope and what is already in it (story 37).
    /// Shown before anything is confirmed (ui-spec §9).
    var groupAdditionPreview: ScopeAdditionPreview? {
        guard let selection = groupSelection.selection, let scope = commitment?.scope else {
            return nil
        }
        return ScopeAdditionPreview(
            selection: selection,
            collectionSnapshot: collection.websites,
            against: scope
        )
    }

    var groups: [Group] { collection.groups }

    var collectionWebsiteCount: Int { collection.websites.count }

    func websiteCount(inGroup id: Group.ID) -> Int {
        collection.websites.count { $0.groups.contains(id) }
    }

    var canConfirmAddGroups: Bool {
        guard !isCommanding, let preview = groupAdditionPreview else { return false }
        return !preview.addsNothing
    }

    func confirmAddGroups() async {
        guard let selection = groupSelection.selection, canConfirmAddGroups else { return }
        // The very snapshot the preview was resolved from travels with the
        // request, so the daemon resolves the same Websites the user just read
        // (ADR 0005).
        let snapshot = collection.websites

        let accepted = await perform {
            try await self.authority.strengthen(
                .selection(selection, collectionSnapshot: snapshot)
            )
        }
        if accepted { dismissSheet() }
    }

    // MARK: - Extend the End Time

    /// The amounts still inside the original 24-hour boundary.
    ///
    /// Empty means there is no End Time left to add — the surface then says why
    /// rather than showing nothing (ui-spec §9).
    var extensionOptions: [ExtensionOption] {
        guard let commitment else { return [] }
        return ExtensionOption.available(within: commitment.maximumExtension(asOf: now))
    }

    /// Why extension is unavailable, or `nil` when it is available. Never a
    /// disabled control with no explanation (ADR 0004).
    var extensionUnavailableReason: String? {
        guard let commitment, extensionOptions.isEmpty else { return nil }
        return ActiveCommitmentCopy.boundaryReached(
            latestPermittedEndTime: endTimeFormatter.text(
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
        !isCommanding && projectedEndTimeAfterExtension != nil
    }

    /// Moves the End Time later.
    ///
    /// The boundary is checked twice on purpose. Here, against the original
    /// activation instant, so the UI never sends something it knows is out of
    /// bounds; and again inside the daemon, which is the authority and would
    /// refuse it anyway (ADR 0004, stories 39–40). Neither check can move the
    /// End Time earlier — the request has no way to express that.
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
    /// streak, no "hours saved" (ADR 0011, App Map decision #7).
    func acknowledgeExpiry() {
        hasAcknowledgedExpiry = true
    }

    /// Returns to Idle on its own after a short interval, so the moment closes
    /// itself for a user who has already walked away.
    func returnToIdleAfterExpiry(
        after interval: Duration = ActiveCommitmentModel.expiryAutoReturnInterval
    ) async {
        try? await Task.sleep(for: interval)
        guard !Task.isCancelled else { return }
        acknowledgeExpiry()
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
        guard !isCommanding else { return false }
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
