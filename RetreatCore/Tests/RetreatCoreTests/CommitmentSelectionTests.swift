import Foundation
import Testing

@testable import RetreatCore

@Suite("CommitmentSelection: an empty choice is unrepresentable (ADR 0003)")
struct CommitmentSelectionTests {
    @Test("NonEmptySet cannot be built from an empty collection")
    func emptySetUnrepresentable() {
        #expect(NonEmptySet(Set<Group.ID>()) == nil)
        #expect(NonEmptySet([Group.ID]()) == nil)
    }

    @Test("The variadic initializer always yields at least one element")
    func variadicInitializer() {
        let id = Group.ID()
        let set = NonEmptySet(id)
        #expect(set.count == 1)
        #expect(set.contains(id))
    }

    @Test("Duplicates collapse but never to empty")
    func duplicatesCollapse() {
        let id = Group.ID()
        let set: NonEmptySet<Group.ID>? = NonEmptySet([id, id])
        #expect(set?.count == 1)
    }

    @Test("Decoding an empty Groups choice is rejected")
    func decodingEmptyGroupsRejected() throws {
        // Hand-built JSON for `.groups([])`, which the API cannot construct.
        let json = #"{"groups":{"_0":[]}}"#.data(using: .utf8)!
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(CommitmentSelection.self, from: json)
        }
    }

    @Test("A valid selection round-trips through Codable")
    func codableRoundTrip() throws {
        let selection = CommitmentSelection.groups(NonEmptySet(Group.ID(), Group.ID()))
        let data = try JSONEncoder().encode(selection)
        let decoded = try JSONDecoder().decode(CommitmentSelection.self, from: data)
        #expect(decoded == selection)

        let all = CommitmentSelection.allWebsites
        let allData = try JSONEncoder().encode(all)
        #expect(try JSONDecoder().decode(CommitmentSelection.self, from: allData) == all)
    }
}
