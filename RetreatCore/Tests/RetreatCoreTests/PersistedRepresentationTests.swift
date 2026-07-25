import Foundation
import Testing

@testable import RetreatCore

/// The persisted shape of the collection types (written by ticket 0002's
/// store). Domains and Group identities are coded as plain strings so a stored
/// record is readable and stable.
struct PersistedRepresentationTests {
    @Test func websiteCodesAsItsDomainAndGroupIdentities() throws {
        let groupID = Group.ID(rawValue: UUID(uuidString: "1D31B0B0-0000-4000-8000-000000000001")!)
        let website = Website(domain: Domain("reddit.com")!, groups: [groupID])

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(website), as: UTF8.self)

        #expect(
            json == #"{"domain":"reddit.com","groups":["1D31B0B0-0000-4000-8000-000000000001"]}"#
        )
        #expect(try JSONDecoder().decode(Website.self, from: Data(json.utf8)) == website)
    }

    @Test func groupCodesAsAnIdentityAndName() throws {
        let group = Group(
            id: Group.ID(rawValue: UUID(uuidString: "1D31B0B0-0000-4000-8000-000000000002")!),
            name: "Social"
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(group), as: UTF8.self)

        #expect(json == #"{"id":"1D31B0B0-0000-4000-8000-000000000002","name":"Social"}"#)
        #expect(try JSONDecoder().decode(Group.self, from: Data(json.utf8)) == group)
    }
}
