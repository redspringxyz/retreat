import Foundation
import RetreatCore
import RetreatIPC

/// Replies and pushes can arrive in either order. A relaunch starts a new
/// sequence. Once a process has been superseded, ignore its queued replies.
struct StatusSequence {
    private var instance: UUID?
    private var revision: UInt64 = 0
    private var retired: Set<UUID> = []

    mutating func accepts(_ status: DaemonStatus) -> Bool {
        guard let incoming = status.daemonInstanceID, let next = status.statusRevision else {
            return instance == nil
        }
        guard !retired.contains(incoming) else { return false }
        if instance == incoming {
            guard next >= revision else { return false }
        } else {
            if let instance { retired.insert(instance) }
            instance = incoming
        }
        revision = next
        return true
    }
}

/// A draft belongs to one presentation only. Discarding it also discards
/// unconfirmed input and the previous subdomain choice.
struct StrengtheningDraft {
    var chosenCollectionDomains: Set<Domain> = []
    var typedWebsite = ""
    var typedAddition: PendingWebsiteAddition?
    var typedWebsiteProblem: String?
    var chosenGroups: Set<Group.ID> = []
    var chosenExtension: ExtensionOption?

    func additions(in websites: [Website], beyond scope: Scope) -> [Domain] {
        var domains = chosenCollectionDomains
        for website in websites where !website.groups.isDisjoint(with: chosenGroups) {
            domains.insert(website.domain)
        }
        if let typed = typedAddition?.resolvedDomain { domains.insert(typed) }
        return domains.filter { !scope.covers($0) }.sorted()
    }
}
