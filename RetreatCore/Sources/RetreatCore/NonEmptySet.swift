/// A set that is guaranteed non-empty by construction.
///
/// Used by ``CommitmentSelection`` so that "some Groups" can never silently be
/// zero Groups (ADR 0003: an empty choice must be unrepresentable — the
/// complete collection is only ever expressed as the explicit All Websites
/// case).
public struct NonEmptySet<Element: Hashable>: Hashable {
    private var storage: Set<Element>

    public init(_ first: Element, _ rest: Element...) {
        var set = Set(rest)
        set.insert(first)
        self.storage = set
    }

    /// Returns `nil` when the sequence contains no elements.
    public init?(_ elements: some Sequence<Element>) {
        let set = Set(elements)
        guard !set.isEmpty else { return nil }
        self.storage = set
    }

    public var elements: Set<Element> { storage }
    public var count: Int { storage.count }

    public func contains(_ element: Element) -> Bool {
        storage.contains(element)
    }

    public mutating func insert(_ element: Element) {
        storage.insert(element)
    }
}

extension NonEmptySet: Sendable where Element: Sendable {}

extension NonEmptySet: Sequence {
    public func makeIterator() -> Set<Element>.Iterator {
        storage.makeIterator()
    }
}

extension NonEmptySet: Codable where Element: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let set = try container.decode(Set<Element>.self)
        guard let nonEmpty = NonEmptySet(set) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "NonEmptySet cannot be decoded from an empty collection"
            )
        }
        self = nonEmpty
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(storage)
    }
}
