import Foundation
import Observation
import RetreatCore

/// The app-side authority for the Website/Group collection and preferences:
/// an observable in-memory model backed by atomic JSON files under
/// `~/Library/Application Support/Retreat/`.
///
/// Active Commitment and Scope state is deliberately *not* here — it belongs
/// to the privileged daemon (tickets 0003/0006). That separation is the
/// mechanism behind ADR 0005: editing the collection can never reach an
/// active Scope, so edits affect future Commitments only.
@MainActor
@Observable
public final class CollectionStore {
    /// Every Website in the collection, ordered by domain.
    public private(set) var websites: [Website] = []

    /// Every Group, in the order the user created them. Groups are labels over
    /// the one collection, never separate lists (ADR 0003).
    public private(set) var groups: [Group] = []

    /// App preferences (ui-spec §13). Assigning saves.
    ///
    /// **Assigning an equal value is not a change: it saves nothing and, just
    /// as load-bearing, publishes nothing to observers.** Written by hand for
    /// that second half — the `@Observable` macro's generated setter announces
    /// every assignment, equal or not, and a preference read by a *scene*
    /// cannot survive that.
    ///
    /// The loop it closes, seen on the first launch of the composed app
    /// (issue #52): `MenuBarExtra(isInserted:)` echoes the status item's
    /// current visibility back through its binding on every scene update, that
    /// binding writes ``Preferences/showsMenuBarExtra`` straight back at the
    /// value it already held, an unconditional announcement invalidates the
    /// scene that read it, the invalidation rebuilds the menu bar, and the
    /// rebuild echoes again — a runloop-observer spin at 100% CPU that never
    /// settles. Deduplicating here breaks the edge for every preference a
    /// scene may ever read, which is the only place it can be broken once.
    ///
    /// The same discipline is why the app's `MenuBarStatusLabel` exists a
    /// level down: what a scene observes, it re-renders whole.
    public var preferences: Preferences {
        get {
            access(keyPath: \.preferences)
            return storedPreferences
        }
        set {
            guard newValue != storedPreferences else { return }
            withMutation(keyPath: \.preferences) { storedPreferences = newValue }
            savePreferences()
        }
    }

    @ObservationIgnored private var storedPreferences: Preferences

    /// Problems the UI can surface. Never fatal: the store always comes up.
    public private(set) var recoverableErrors: [CollectionStoreError] = []

    private static let writer = DispatchQueue(label: "com.redspring.Retreat.storage", qos: .utility)
    private let backgroundWrites: Bool
    private var batchDepth = 0
    private var needsSave = false
    public private(set) var pendingWrites = 0

    /// Drain queued writes before quitting, reopening or deleting the directory.
    public static func flushPendingWrites() { writer.sync {} }
    public func flush() { Self.flushPendingWrites() }

    /// One recoverable generation per user operation, including multi-row edits.
    public func batch(_ edit: () -> Void) {
        batchDepth += 1
        edit()
        batchDepth -= 1
        if batchDepth == 0 && needsSave { save() }
    }

    private let collectionFile: JSONFile<StoredCollection>
    private let preferencesFile: JSONFile<StoredPreferences>

    /// Opens the store in `directory`, creating it on the first save.
    ///
    /// Unreadable files never stop the app: the affected part starts empty (or
    /// at its defaults) and the problem lands in ``recoverableErrors``.
    public init(directory: URL, backgroundWrites: Bool = false) {
        self.backgroundWrites = backgroundWrites
        Self.flushPendingWrites()
        collectionFile = JSONFile(url: directory.appendingPathComponent("collection.json"))
        preferencesFile = JSONFile(url: directory.appendingPathComponent("preferences.json"))

        let loadedPreferences = preferencesFile.load()
        storedPreferences = loadedPreferences.value?.preferences ?? Preferences()

        let loadedCollection = collectionFile.load()
        if let stored = loadedCollection.value {
            groups = stored.groups
            websites = stored.websites
            sortWebsitesByDomain()
        }
        recoverableErrors = [loadedCollection.error, loadedPreferences.error].compactMap { $0 }
    }

    /// The standard store location: `~/Library/Application Support/Retreat/`.
    public static func applicationSupportDirectory() throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        .appendingPathComponent("Retreat", isDirectory: true)
    }

    /// Drops the errors already shown to the user.
    public func acknowledgeRecoverableErrors() {
        recoverableErrors.removeAll()
    }

    /// Adds a Website for `domain`, or hands back the one already there.
    ///
    /// A Website is a unique domain, so re-adding is not an error: the UI
    /// selects and highlights the existing record instead (story 2,
    /// ui-spec §7).
    @discardableResult
    public func addWebsite(domain: Domain) -> AddWebsiteOutcome {
        if let existing = website(for: domain) {
            return .alreadyInCollection(existing)
        }
        let website = Website(domain: domain)
        websites.append(website)
        sortWebsitesByDomain()
        save()
        return .added(website)
    }

    /// Adds the Website a normalization result resolves to (ADR 0002).
    ///
    /// The registrable domain is the default; ``SubdomainChoice/narrowerSubdomain``
    /// is the user's deliberate opt-in to keep an intentional narrower
    /// subdomain, and is ignored when the input offered no such choice.
    @discardableResult
    public func addWebsite(
        _ normalization: DomainNormalizationResult,
        choosing choice: SubdomainChoice = .registrableDomain
    ) -> AddWebsiteOutcome {
        switch choice {
        case .registrableDomain:
            addWebsite(domain: normalization.registrableDomain)
        case .narrowerSubdomain:
            addWebsite(domain: normalization.narrowAlternative ?? normalization.registrableDomain)
        }
    }

    /// Changes a Website's domain, keeping its Group membership. A Website is
    /// a unique domain, so renaming onto one already in the collection is
    /// rejected rather than merging two records.
    @discardableResult
    public func renameWebsite(_ domain: Domain, to newDomain: Domain) throws -> Website {
        let index = try indexOfWebsite(domain)
        if newDomain != domain, let existing = website(for: newDomain) {
            throw CollectionMutationError.websiteAlreadyExists(existing)
        }
        let renamed = Website(domain: newDomain, groups: websites[index].groups)
        websites[index] = renamed
        sortWebsitesByDomain()
        save()
        return renamed
    }

    /// Removes a Website from the collection, returning it, or `nil` when the
    /// collection did not contain it.
    ///
    /// This edits the collection only. If the domain is in an active Scope it
    /// stays unavailable until the End Time (ADR 0005); the confirmation that
    /// says so belongs to the UI (ticket 0008).
    @discardableResult
    public func deleteWebsite(_ domain: Domain) -> Website? {
        guard let index = websites.firstIndex(where: { $0.domain == domain }) else {
            return nil
        }
        let removed = websites.remove(at: index)
        save()
        return removed
    }

    public func website(for domain: Domain) -> Website? {
        websites.first { $0.domain == domain }
    }

    // MARK: - Groups

    @discardableResult
    public func createGroup(named name: String) -> Group {
        let group = Group(name: name)
        groups.append(group)
        save()
        return group
    }

    public func renameGroup(_ id: Group.ID, to name: String) throws {
        guard let index = groups.firstIndex(where: { $0.id == id }) else {
            throw CollectionMutationError.unknownGroup(id)
        }
        groups[index].name = name
        save()
    }

    public func group(for id: Group.ID) -> Group? {
        groups.first { $0.id == id }
    }

    /// The Websites in `id`, ordered by domain.
    public func websites(inGroup id: Group.ID) -> [Website] {
        websites.filter { $0.groups.contains(id) }
    }

    /// Websites in no Group. First-class members of the collection: the
    /// All Websites choice always includes them (ADR 0003).
    public var ungroupedWebsites: [Website] {
        websites.filter(\.groups.isEmpty)
    }

    /// What deleting a Group would do, so a confirmation can name the counts
    /// exactly ("Also delete N Websites that belong only to this Group").
    public func deletionImpact(ofGroup id: Group.ID) throws -> GroupDeletionImpact {
        guard let group = group(for: id) else {
            throw CollectionMutationError.unknownGroup(id)
        }
        return GroupDeletionImpact(group: group, members: websites(inGroup: id))
    }

    /// Deletes a Group. By default this removes only the classification
    /// (ADR 0003): every Website survives, minus that Group.
    ///
    /// `alsoDeletingExclusiveWebsites` is the user's unchecked opt-in from the
    /// confirmation. Even then, Websites shared with another Group always
    /// survive, and Websites in no Group are never touched.
    ///
    /// Neither path can affect an active Commitment: a Scope is resolved at
    /// activation and lives with the daemon (ADR 0005). A Website whose domain
    /// is in an active Scope stays unavailable until the End Time — the wording
    /// of that warning belongs to the UI (ticket 0008).
    @discardableResult
    public func deleteGroup(
        _ id: Group.ID,
        alsoDeletingExclusiveWebsites: Bool = false
    ) throws -> GroupDeletionResult {
        let impact = try deletionImpact(ofGroup: id)
        let deleted = alsoDeletingExclusiveWebsites ? impact.exclusiveWebsites : []
        let deletedDomains = Set(deleted.map(\.domain))

        websites.removeAll { deletedDomains.contains($0.domain) }
        for index in websites.indices {
            websites[index].groups.remove(id)
        }
        groups.removeAll { $0.id == id }
        save()

        // Survivors are reported as they are now, with this Group already gone
        // from their membership.
        let memberDomains = Set(impact.members.map(\.domain))
        return GroupDeletionResult(
            group: impact.group,
            deletedWebsites: deleted,
            keptWebsites: websites.filter { memberDomains.contains($0.domain) }
        )
    }

    // MARK: - Membership

    /// Replaces a Website's Group membership. An empty set means ungrouped.
    public func setGroups(_ groupIDs: Set<Group.ID>, forWebsite domain: Domain) throws {
        let index = try indexOfWebsite(domain)
        for id in groupIDs where group(for: id) == nil {
            throw CollectionMutationError.unknownGroup(id)
        }
        websites[index].groups = groupIDs
        save()
    }

    public func addWebsite(_ domain: Domain, toGroup id: Group.ID) throws {
        var membership = websites[try indexOfWebsite(domain)].groups
        membership.insert(id)
        try setGroups(membership, forWebsite: domain)
    }

    public func removeWebsite(_ domain: Domain, fromGroup id: Group.ID) throws {
        var membership = websites[try indexOfWebsite(domain)].groups
        membership.remove(id)
        try setGroups(membership, forWebsite: domain)
    }

    // MARK: - Persistence

    private func indexOfWebsite(_ domain: Domain) throws -> Int {
        guard let index = websites.firstIndex(where: { $0.domain == domain }) else {
            throw CollectionMutationError.unknownWebsite(domain)
        }
        return index
    }

    private func sortWebsitesByDomain() {
        websites.sort { $0.domain < $1.domain }
    }

    private func save() {
        guard batchDepth == 0 else {
            needsSave = true
            return
        }
        needsSave = false
        persist(StoredCollection(websites: websites, groups: groups), to: collectionFile)
    }

    private func savePreferences() {
        persist(StoredPreferences(preferences: storedPreferences), to: preferencesFile)
    }

    private func persist<Document: StoredDocument>(_ value: Document, to file: JSONFile<Document>) {
        guard backgroundWrites else {
            if let error = file.save(value) { recoverableErrors.append(error) }
            return
        }
        pendingWrites += 1
        Self.writer.async { [weak self] in
            let error = file.save(value)
            Task { @MainActor [weak self] in
                guard let self else { return }
                pendingWrites -= 1
                if let error, !recoverableErrors.contains(error) {
                    recoverableErrors.append(error)
                }
            }
        }
    }
}
