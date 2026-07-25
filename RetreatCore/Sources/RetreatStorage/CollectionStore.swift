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
    public var preferences: Preferences {
        didSet {
            guard preferences != oldValue else { return }
            savePreferences()
        }
    }

    /// Problems the UI can surface. Never fatal: the store always comes up.
    public private(set) var recoverableErrors: [CollectionStoreError] = []

    private let collectionFile: JSONFile<StoredCollection>
    private let preferencesFile: JSONFile<StoredPreferences>

    /// Opens the store in `directory`, creating it on the first save.
    ///
    /// Unreadable files never stop the app: the affected part starts empty (or
    /// at its defaults) and the problem lands in ``recoverableErrors``.
    public init(directory: URL) {
        collectionFile = JSONFile(url: directory.appendingPathComponent("collection.json"))
        preferencesFile = JSONFile(url: directory.appendingPathComponent("preferences.json"))

        let loadedPreferences = preferencesFile.load()
        preferences = loadedPreferences.value?.preferences ?? Preferences()

        let loadedCollection = collectionFile.load()
        if let stored = loadedCollection.value {
            groups = stored.groups
            websites = stored.websites.sorted { $0.domain < $1.domain }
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
        websites.sort { $0.domain < $1.domain }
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
        guard let index = websites.firstIndex(where: { $0.domain == domain }) else {
            throw CollectionMutationError.unknownWebsite(domain)
        }
        if newDomain != domain, let existing = website(for: newDomain) {
            throw CollectionMutationError.websiteAlreadyExists(existing)
        }
        let renamed = Website(domain: newDomain, groups: websites[index].groups)
        websites[index] = renamed
        websites.sort { $0.domain < $1.domain }
        save()
        return renamed
    }

    /// Removes a Website from the collection, returning it, or `nil` when the
    /// collection did not contain it.
    ///
    /// This edits the collection only. If the domain is in an active Scope it
    /// stays blocked until the End Time (ADR 0005); the confirmation that says
    /// so belongs to the UI (ticket 0008).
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
    /// activation and lives with the daemon (ADR 0005). Deleting a Website
    /// whose domain is in an active Scope leaves it blocked until the End Time
    /// — the wording of that warning belongs to the UI (ticket 0008).
    @discardableResult
    public func deleteGroup(
        _ id: Group.ID,
        alsoDeletingExclusiveWebsites: Bool = false
    ) throws -> GroupDeletionResult {
        let impact = try deletionImpact(ofGroup: id)

        if alsoDeletingExclusiveWebsites {
            let doomed = Set(impact.exclusiveWebsites.map(\.domain))
            websites.removeAll { doomed.contains($0.domain) }
        }
        for index in websites.indices {
            websites[index].groups.remove(id)
        }
        groups.removeAll { $0.id == id }
        save()

        let deleted = alsoDeletingExclusiveWebsites ? impact.exclusiveWebsites : []
        let deletedDomains = Set(deleted.map(\.domain))
        return GroupDeletionResult(
            group: impact.group,
            deletedWebsites: deleted,
            unclassifiedWebsites: impact.members.filter { !deletedDomains.contains($0.domain) }
        )
    }

    // MARK: - Membership

    /// Replaces a Website's Group membership. An empty set means ungrouped.
    public func setGroups(_ groupIDs: Set<Group.ID>, forWebsite domain: Domain) throws {
        guard let index = websites.firstIndex(where: { $0.domain == domain }) else {
            throw CollectionMutationError.unknownWebsite(domain)
        }
        for id in groupIDs where group(for: id) == nil {
            throw CollectionMutationError.unknownGroup(id)
        }
        websites[index].groups = groupIDs
        save()
    }

    public func addWebsite(_ domain: Domain, toGroup id: Group.ID) throws {
        var membership = try existingWebsite(domain).groups
        membership.insert(id)
        try setGroups(membership, forWebsite: domain)
    }

    public func removeWebsite(_ domain: Domain, fromGroup id: Group.ID) throws {
        var membership = try existingWebsite(domain).groups
        membership.remove(id)
        try setGroups(membership, forWebsite: domain)
    }

    private func existingWebsite(_ domain: Domain) throws -> Website {
        guard let website = website(for: domain) else {
            throw CollectionMutationError.unknownWebsite(domain)
        }
        return website
    }

    // MARK: - Persistence

    private func save() {
        let document = StoredCollection(websites: websites, groups: groups)
        if let error = collectionFile.save(document) {
            recoverableErrors.append(error)
        }
    }

    private func savePreferences() {
        if let error = preferencesFile.save(StoredPreferences(preferences: preferences)) {
            recoverableErrors.append(error)
        }
    }
}
