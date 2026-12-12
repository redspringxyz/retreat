import Foundation
import Observation
import RetreatCore
import RetreatStorage

/// Which sidebar row is chosen. **All Websites** is a positive, explicit
/// choice, never the meaning of "nothing selected" (ADR 0003, story 12).
enum SidebarSelection: Hashable, Sendable {
    case allWebsites
    case group(Group.ID)
}

/// A Website removal awaiting confirmation.
struct PendingWebsiteDeletion: Hashable, Sendable, Identifiable {
    let copy: WebsiteDeletionCopy
    var id: Domain { copy.domain }
}

/// A Group deletion awaiting confirmation, with the opt-in the user has not
/// checked yet — unchecked is the default, always (ADR 0003, story 15).
struct PendingGroupDeletion: Hashable, Sendable, Identifiable {
    let copy: GroupDeletionCopy
    var alsoDeletesExclusiveWebsites = false
    var id: Group.ID { copy.impact.group.id }
}

/// Everything the collection window decides, kept out of the views so it can be
/// tested directly.
///
/// The window is a presentation and command surface only: it edits the
/// collection through ticket 0002's ``CollectionStore`` and reads active
/// Commitment state through ``EnforcementStatusSource``. It can never reach an
/// active Scope — that lives with the daemon, which is exactly why collection
/// edits affect future Commitments only (ADR 0005).
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
@Observable
final class CollectionViewModel {
    private let store: CollectionStore
    let enforcement: any EnforcementStatusSource

    private let normalizer: DomainNormalizer
    private let endTimeFormatter: ProjectedEndTimeFormatter

    // MARK: Navigation & selection

    var sidebarSelection: SidebarSelection = .allWebsites
    var selectedDomains: Set<Domain> = []
    var filterText = ""

    // MARK: Add a Website

    var draftWebsite = ""
    /// The subdomain question — the only add that asks (ux-overhaul
    /// wireframes). Every other add saves directly with a transient note.
    var pendingAddition: PendingWebsiteAddition?
    var addWebsiteError: String?
    /// The row to scroll to and flash after an add or a duplicate add.
    var highlightedDomain: Domain?
    /// The transient note beside the fresh row: what was saved and what it
    /// covers — ADR 0002's visible normalization without a modal toll booth.
    var freshAdditionNote: String?

    // MARK: Confirmations

    var pendingWebsiteDeletion: PendingWebsiteDeletion?
    var pendingGroupDeletion: PendingGroupDeletion?

    init(
        store: CollectionStore,
        enforcement: any EnforcementStatusSource,
        normalizer: DomainNormalizer = DomainNormalizer(),
        endTimeFormatter: ProjectedEndTimeFormatter = ProjectedEndTimeFormatter()
    ) {
        self.store = store
        self.enforcement = enforcement
        self.normalizer = normalizer
        self.endTimeFormatter = endTimeFormatter
    }

    // MARK: - Derived state

    var status: EnforcementStatus { enforcement.status }

    /// The footer's quiet note while a Commitment is active.
    var collectionEditHint: String? {
        EnforcementRibbon.collectionEditHint(for: status)
    }

    /// The setup-incomplete gate, or `nil` once onboarding has passed
    /// (ADR 0014, ticket 0011).
    var setupGate: SetupGate? { SetupGate.describing(status) }

    /// Whether the window renders a start entry point **at all**.
    ///
    /// Not the same question as whether it is enabled, and only setup
    /// incomplete answers it "no". Before the end-to-end enforcement test has
    /// passed there is no Commitment path to press — ADR 0014 puts a proof in
    /// front of the first one — and a disabled button still claims the path
    /// exists and is merely shut for now. (In that state the setup flow is
    /// the window's whole content, so nothing here renders anyway.)
    ///
    /// Every other unavailable state keeps the control and says for itself why
    /// it cannot be pressed, which is a different and honest thing: a fail-open
    /// Mac is temporarily refusing a Commitment it could otherwise take.
    var offersStartEntryPoint: Bool { setupGate == nil }

    var groups: [Group] { store.groups }

    var isCollectionEmpty: Bool { store.websites.isEmpty }

    /// The collection as it stands right now, for a flow that has to resolve a
    /// Scope from it (ticket 0009).
    ///
    /// A value copy on purpose: the activation flow reads the collection once,
    /// at the moment it opens, so an edit made while the flow is open cannot
    /// change the Scope the user is previewing — and the Scope the daemon
    /// resolves is the one the user actually read (ADR 0005).
    var collectionSnapshot: [Website] { store.websites }

    /// The Websites a sidebar choice covers. All Websites includes ungrouped
    /// Websites, because they are first-class members of it (ADR 0003).
    func websites(for selection: SidebarSelection) -> [Website] {
        switch selection {
        case .allWebsites: store.websites
        case .group(let id): store.websites(inGroup: id)
        }
    }

    /// The Websites the list shows: the sidebar choice, narrowed by the filter.
    var visibleWebsites: [Website] {
        let scoped = websites(for: sidebarSelection)
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return scoped }
        return scoped.filter { $0.domain.name.contains(query) }
    }

    var selectedSidebarTitle: String {
        switch sidebarSelection {
        case .allWebsites: "All Websites"
        case .group(let id): store.group(for: id)?.name ?? "All Websites"
        }
    }

    func websiteCount(for selection: SidebarSelection) -> Int {
        websites(for: selection).count
    }

    /// The footer tally, e.g. `"14 websites"`.
    var collectionSummary: String {
        counted(store.websites.count, "website", "websites")
    }

    /// While a Commitment is active there is no second-Commitment path: the
    /// primary action becomes strengthening the running one (ADR 0006).
    /// The flow behind it is ticket 0009's (and 0010's for strengthen).
    var startCommitmentTitle: String {
        status.activeCommitment == nil ? "Start Commitment…" : "Strengthen Commitment…"
    }

    /// Why the primary action is unavailable, or `nil` when it is available.
    /// Shown rather than left mysterious (ui-spec §2).
    var startCommitmentUnavailableReason: String? {
        // While active the action strengthens the running Commitment instead,
        // and strengthening is never gated (the one-way rule outranks the
        // readiness check).
        if status.activeCommitment != nil { return nil }
        if let reason = EnforcementRibbon.startUnavailableReason(for: status) { return reason }
        if store.websites.isEmpty {
            return "Add a website first — a Commitment needs at least one."
        }
        return nil
    }

    /// The Groups a Website belongs to, in the order the user created them.
    func groupTokens(for website: Website) -> [Group] {
        store.groups.filter { website.groups.contains($0.id) }
    }

    func matching(for website: Website) -> WebsiteMatching {
        WebsiteMatching.of(website.domain)
    }

    /// Storage problems worth telling the user about (ticket 0002's contract).
    var isSaving: Bool { store.pendingWrites > 0 }
    var loadsWebsiteIcons: Bool { store.preferences.loadsWebsiteIcons }

    var storageWarnings: [String] {
        store.recoverableErrors.map(\.userFacingMessage)
    }

    func acknowledgeStorageWarnings() {
        store.acknowledgeRecoverableErrors()
    }

    // MARK: - Adding a Website

    /// Resolves the draft input and adds it directly — pressing Return is the
    /// add. The one input that opens a question is a typed subdomain, because
    /// that is the one add with a real question to answer (ux-overhaul
    /// wireframes; ADR 0002's normalization stays visible through the saved
    /// row and its transient note).
    func submitDraftWebsite() {
        let input = draftWebsite.trimmingCharacters(in: .whitespacesAndNewlines)
        addWebsiteError = nil
        guard !input.isEmpty else { return }

        let normalization: DomainNormalizationResult
        do {
            normalization = try normalizer.normalize(input)
        } catch let error as DomainNormalizationError {
            addWebsiteError = AddWebsiteErrorCopy.message(for: error)
            return
        } catch {
            addWebsiteError = AddWebsiteErrorCopy.message(for: .invalidHostname(input))
            return
        }

        let candidate = PendingWebsiteAddition(
            input: input,
            normalization: normalization,
            existingDomains: Set(store.websites.map(\.domain))
        )

        if candidate.offersSubdomainChoice {
            pendingAddition = candidate
            return
        }

        add(candidate)
        draftWebsite = ""
    }

    func cancelPendingAddition() {
        pendingAddition = nil
    }

    /// Saves the staged subdomain choice — the popover's Add.
    func confirmPendingAddition() {
        guard let pending = pendingAddition else { return }
        pendingAddition = nil
        add(pending)
        draftWebsite = ""
    }

    /// Saves a resolved addition — the only place in this window that adds one.
    ///
    /// Adding while a Group is selected adds into that Group; the row appears
    /// where the user is rather than bouncing them back to All Websites.
    private func add(_ candidate: PendingWebsiteAddition) {
        let outcome = store.addWebsite(candidate.normalization, choosing: candidate.choice)
        let domain = outcome.website.domain
        if case .group(let id) = sidebarSelection, !isWebsite(domain, inGroup: id) {
            toggleGroup(id, forWebsite: domain)
        }
        freshAdditionNote = additionNote(
            for: domain,
            input: candidate.input,
            wasAlreadyInCollection: outcome.wasAlreadyInCollection
        )
        reveal(domain)
    }

    /// The transient note beside the fresh row. It carries the two facts the
    /// old confirmation sheet existed for: the name that was actually saved,
    /// and what it covers — each shown only when it says something.
    private func additionNote(
        for domain: Domain,
        input: String,
        wasAlreadyInCollection: Bool
    ) -> String {
        if wasAlreadyInCollection { return "already in your collection" }
        let added = input.lowercased() == domain.name ? "added" : "added as \(domain.name)"
        let coverage =
            switch WebsiteMatching.of(domain) {
            case .domainAndSubdomains: "covers all subdomains"
            case .subdomainOnly: "just this subdomain"
            }
        return "\(added) — \(coverage)"
    }

    /// Makes a row visible and selects it, clearing whatever was hiding it.
    private func reveal(_ domain: Domain) {
        if !filterText.isEmpty, !domain.name.lowercased().contains(filterText.lowercased()) {
            filterText = ""
        }
        if case .group(let id) = sidebarSelection,
            store.website(for: domain)?.groups.contains(id) != true
        {
            sidebarSelection = .allWebsites
        }
        selectedDomains = [domain]
        highlightedDomain = domain
    }

    func clearHighlight() {
        highlightedDomain = nil
        freshAdditionNote = nil
    }

    // MARK: - Group membership

    func isWebsite(_ domain: Domain, inGroup id: Group.ID) -> Bool {
        store.website(for: domain)?.groups.contains(id) ?? false
    }

    /// Toggles one Group on a Website. Unchecking every Group leaves it
    /// ungrouped — still a first-class member of All Websites (ADR 0003).
    func toggleGroup(_ id: Group.ID, forWebsite domain: Domain) {
        do {
            if isWebsite(domain, inGroup: id) {
                try store.removeWebsite(domain, fromGroup: id)
            } else {
                try store.addWebsite(domain, toGroup: id)
            }
        } catch {
            // The only failures are an unknown Website or Group, which means
            // the row the user acted on is already gone. Nothing to say.
        }
    }

    /// Handles a row dragged onto a sidebar Group — the secondary assignment
    /// path (App Map decision #5). Returns whether anything was assigned.
    @discardableResult
    func assignDroppedDomainNames(_ names: [String], toGroup id: Group.ID) -> Bool {
        var assigned = false
        store.batch {
            for name in names {
                guard let domain = Domain(name), store.website(for: domain) != nil else { continue }
                if !isWebsite(domain, inGroup: id) {
                    toggleGroup(id, forWebsite: domain)
                }
                assigned = true
            }
        }
        return assigned
    }

    @discardableResult
    func createGroup(named name: String) -> Group? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return store.createGroup(named: trimmed)
    }

    func renameGroup(_ id: Group.ID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try? store.renameGroup(id, to: trimmed)
    }

    // MARK: - Deleting a Website

    /// Removes a website, or stages the one removal that asks.
    ///
    /// A domain covered by the running Commitment gets the confirmation — it
    /// stays blocked until the end, and that has to be read first (ADR 0005).
    /// Every other removal is reversible, so it happens directly with ⌘Z as
    /// the safety net instead of a dialog (ux-overhaul wireframes).
    func requestWebsiteDeletion(
        _ domain: Domain,
        undoManager: UndoManager? = nil,
        asOf now: Date = .now
    ) {
        if let commitment = status.activeCommitment, commitment.scope.covers(domain) {
            let endTime = endTimeFormatter.text(
                for: commitment.projectedEndTime(asOf: now),
                asOf: now
            )
            pendingWebsiteDeletion = PendingWebsiteDeletion(
                copy: WebsiteDeletionCopy(domain: domain, activeScopeEndTime: endTime)
            )
            return
        }
        removeNow(domain, undoManager: undoManager)
    }

    /// The delete key over a multi-selection: reversible rows go directly (one
    /// ⌘Z brings them all back); a row the running Commitment covers raises
    /// its confirmation.
    func removeSelectedWebsites(undoManager: UndoManager? = nil, asOf now: Date = .now) {
        store.batch {
            for domain in selectedDomains {
                requestWebsiteDeletion(domain, undoManager: undoManager, asOf: now)
            }
        }
    }

    func cancelWebsiteDeletion() {
        pendingWebsiteDeletion = nil
    }

    func confirmWebsiteDeletion() {
        guard let pending = pendingWebsiteDeletion else { return }
        store.deleteWebsite(pending.copy.domain)
        selectedDomains.remove(pending.copy.domain)
        if highlightedDomain == pending.copy.domain { clearHighlight() }
        pendingWebsiteDeletion = nil
    }

    private func removeNow(_ domain: Domain, undoManager: UndoManager?) {
        guard let website = store.website(for: domain) else { return }
        store.deleteWebsite(domain)
        selectedDomains.remove(domain)
        if highlightedDomain == domain { clearHighlight() }
        registerRestore(of: website, with: undoManager)
    }

    /// ⌘Z after a direct removal puts the website back, groups and all — and
    /// registers the redo, so the pair keeps working in both directions.
    private func registerRestore(of website: Website, with undoManager: UndoManager?) {
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.restore(website, undoManager: undoManager)
            }
        }
        undoManager?.setActionName("Remove Website")
    }

    private func restore(_ website: Website, undoManager: UndoManager?) {
        store.batch {
            store.addWebsite(domain: website.domain)
            for group in website.groups {
                try? store.addWebsite(website.domain, toGroup: group)
            }
        }
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.removeNow(website.domain, undoManager: undoManager)
            }
        }
        undoManager?.setActionName("Remove Website")
    }

    // MARK: - Deleting a Group

    func requestGroupDeletion(_ id: Group.ID) {
        guard let impact = try? store.deletionImpact(ofGroup: id) else { return }
        pendingGroupDeletion = PendingGroupDeletion(
            copy: GroupDeletionCopy(impact: impact, allGroups: store.groups)
        )
    }

    func cancelGroupDeletion() {
        pendingGroupDeletion = nil
    }

    func confirmGroupDeletion() {
        guard let pending = pendingGroupDeletion else { return }
        let id = pending.copy.impact.group.id
        _ = try? store.deleteGroup(
            id,
            alsoDeletingExclusiveWebsites: pending.alsoDeletesExclusiveWebsites
        )
        if sidebarSelection == .group(id) { sidebarSelection = .allWebsites }
        selectedDomains = selectedDomains.filter { store.website(for: $0) != nil }
        pendingGroupDeletion = nil
    }
}
