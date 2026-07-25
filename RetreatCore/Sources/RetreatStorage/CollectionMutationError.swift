import RetreatCore

/// A collection edit that could not be applied because it named something the
/// collection does not contain. These are programmer/UI-state errors, distinct
/// from the recoverable storage problems in ``CollectionStoreError``.
public enum CollectionMutationError: Error, Hashable, Sendable {
    case unknownWebsite(Domain)
    case unknownGroup(Group.ID)
    /// The new domain for a rename is already a different Website; a Website
    /// is a unique domain.
    case websiteAlreadyExists(Website)
}
