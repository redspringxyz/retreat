import Foundation
import Testing

@testable import RetreatFiltering

@Suite("Bounded, short-lived, in-memory name associations (issue #15, ADR 0011)")
struct NameAddressAssociationsTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test("A recorded name is readable back for its address")
    func recordsAndReads() {
        var associations = NameAddressAssociations()
        associations.record(hostname: "reddit.com", address: FlowAddress("1.2.3.4"), now: now)
        #expect(associations.names(for: FlowAddress("1.2.3.4"), now: now) == ["reddit.com"])
        #expect(associations.names(for: FlowAddress("5.6.7.8"), now: now).isEmpty)
    }

    @Test("Names are matched case-insensitively")
    func namesAreLowercased() {
        var associations = NameAddressAssociations()
        associations.record(hostname: "Reddit.COM", address: FlowAddress("1.2.3.4"), now: now)
        #expect(associations.names(for: FlowAddress("1.2.3.4"), now: now) == ["reddit.com"])
    }

    @Test("An IPv6 zone identifier does not split one host into two")
    func ipv6ZoneIdentifierIsIgnored() {
        var associations = NameAddressAssociations()
        associations.record(hostname: "reddit.com", address: FlowAddress("fe80::1%en0"), now: now)
        #expect(associations.names(for: FlowAddress("fe80::1"), now: now) == ["reddit.com"])
        #expect(associations.names(for: FlowAddress("FE80::1%en5"), now: now) == ["reddit.com"])
    }

    @Test("Associations expire after their lifetime")
    func associationsExpire() {
        var associations = NameAddressAssociations(limits: .init(lifetime: 30))
        let address = FlowAddress("1.2.3.4")
        associations.record(hostname: "reddit.com", address: address, now: now)

        #expect(associations.names(for: address, now: now.addingTimeInterval(29)).count == 1)
        #expect(associations.names(for: address, now: now.addingTimeInterval(31)).isEmpty)
    }

    @Test("Expired entries are evicted, not merely hidden")
    func expiredEntriesAreEvicted() {
        var associations = NameAddressAssociations(limits: .init(lifetime: 30))
        associations.record(hostname: "reddit.com", address: FlowAddress("1.2.3.4"), now: now)
        #expect(associations.addressCount == 1)

        associations.record(
            hostname: "example.com",
            address: FlowAddress("5.6.7.8"),
            now: now.addingTimeInterval(31)
        )
        #expect(associations.addressCount == 1)
    }

    @Test("The address table is bounded, evicting the least recently observed")
    func addressTableIsBounded() {
        var associations = NameAddressAssociations(limits: .init(maximumAddresses: 3))
        for index in 0..<10 {
            associations.record(
                hostname: "host\(index).example",
                address: FlowAddress("10.0.0.\(index)"),
                now: now.addingTimeInterval(Double(index))
            )
        }
        #expect(associations.addressCount == 3)
        #expect(associations.names(for: FlowAddress("10.0.0.9"), now: now).count == 1)
        #expect(associations.names(for: FlowAddress("10.0.0.0"), now: now).isEmpty)
    }

    @Test("Names per address are bounded, dropping the least recently observed")
    func namesPerAddressAreBounded() {
        var associations = NameAddressAssociations(limits: .init(maximumNamesPerAddress: 2))
        let address = FlowAddress("1.2.3.4")
        associations.record(hostname: "a.example", address: address, now: now)
        associations.record(
            hostname: "b.example", address: address, now: now.addingTimeInterval(1))
        associations.record(
            hostname: "c.example", address: address, now: now.addingTimeInterval(2))

        let names = Set(associations.names(for: address, now: now.addingTimeInterval(2)))
        #expect(names == ["b.example", "c.example"])
    }

    @Test("Re-observing a name refreshes it rather than duplicating it")
    func reobservingRefreshes() {
        var associations = NameAddressAssociations(limits: .init(lifetime: 30))
        let address = FlowAddress("1.2.3.4")
        associations.record(hostname: "reddit.com", address: address, now: now)
        associations.record(
            hostname: "reddit.com", address: address, now: now.addingTimeInterval(20))

        let names = associations.names(for: address, now: now.addingTimeInterval(40))
        #expect(names == ["reddit.com"])
    }

    @Test("removeAll forgets everything")
    func removeAllForgetsEverything() {
        var associations = NameAddressAssociations()
        associations.record(hostname: "reddit.com", address: FlowAddress("1.2.3.4"), now: now)
        associations.removeAll()
        #expect(associations.addressCount == 0)
        #expect(associations.names(for: FlowAddress("1.2.3.4"), now: now).isEmpty)
    }

    /// ADR 0011: the association table is enforcement state, and nothing about
    /// it may become a record on disk. `Codable` conformance is the shape that
    /// mistake would take, so its absence is asserted rather than assumed.
    @Test("The association table is not encodable")
    func associationsAreNotEncodable() {
        #expect(!(NameAddressAssociations() is any Encodable))
        #expect(!(NameAddressAssociations() is any Decodable))
    }
}
