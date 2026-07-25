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

extension Group.ID {
    /// Coded as a bare UUID string rather than a wrapper object, so persisted
    /// records (ticket 0002) stay legible: `"groups": ["8B1F…"]`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(UUID.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
