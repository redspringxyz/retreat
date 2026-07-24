import Foundation

/// A user-defined collection of Websites that can be chosen when starting a
/// Commitment. A Website can belong to more than one Group.
public struct Group: Hashable, Sendable, Codable, Identifiable {
    /// Stable identity for a Group, independent of its user-visible name.
    public struct ID: RawRepresentable, Hashable, Sendable, Codable {
        public let rawValue: UUID

        public init(rawValue: UUID) {
            self.rawValue = rawValue
        }

        public init() {
            self.init(rawValue: UUID())
        }
    }

    public let id: ID
    public var name: String

    public init(id: ID = ID(), name: String) {
        self.id = id
        self.name = name
    }
}
