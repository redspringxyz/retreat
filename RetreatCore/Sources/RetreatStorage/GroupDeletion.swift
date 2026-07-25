import RetreatCore

/// What deleting a Group would affect (ADR 0003), in the terms the
/// confirmation dialog needs: how many Websites belong *only* to this Group
/// and are therefore eligible for the unchecked opt-in deletion, and how many
/// are shared with another Group and always survive.
public struct GroupDeletionImpact: Hashable, Sendable {
    public let group: Group

    /// Every Website classified in the Group, ordered by domain.
    public let members: [Website]

    public init(group: Group, members: [Website]) {
        self.group = group
        self.members = members
    }

    /// Websites that belong to this Group and no other. Only these can be
    /// deleted by the opt-in.
    public var exclusiveWebsites: [Website] {
        members.filter { $0.groups == [group.id] }
    }

    /// Websites also classified in at least one other Group. These always
    /// survive; only the classification is removed (story 16).
    public var sharedWebsites: [Website] {
        members.filter { $0.groups.count > 1 }
    }

    public var exclusiveWebsiteCount: Int { exclusiveWebsites.count }
    public var sharedWebsiteCount: Int { sharedWebsites.count }
}

/// What a Group deletion actually did.
public struct GroupDeletionResult: Hashable, Sendable {
    public let group: Group

    /// Websites removed from the collection — empty unless the user opted in,
    /// and never a Website shared with another Group.
    public let deletedWebsites: [Website]

    /// Websites that were in the Group and stayed in the collection, as they
    /// are now: this Group is already gone from their membership, and any other
    /// Group they belong to is untouched.
    public let keptWebsites: [Website]

    public init(group: Group, deletedWebsites: [Website], keptWebsites: [Website]) {
        self.group = group
        self.deletedWebsites = deletedWebsites
        self.keptWebsites = keptWebsites
    }
}
