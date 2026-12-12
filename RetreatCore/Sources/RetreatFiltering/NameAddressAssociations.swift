import Foundation

/// Short-lived, bounded, in-memory associations from an observed remote
/// address to the hostnames seen using it.
///
/// Issue #15 permits exactly this and nothing more: "bounded, short-lived,
/// in-memory name-to-address associations needed for enforcement", with no
/// persisted DNS, flow, browsing, usage, or blocked-attempt history (ADR 0011,
/// stories 81 and 84). The type is therefore a plain value with no file I/O,
/// no `Codable` conformance, and no way to name a location — a future change
/// that tried to write it down would have to add all three.
///
/// The names themselves are kept rather than a precomputed "is it in Scope?"
/// flag, so a Scope that is strengthened mid-Commitment reclassifies
/// already-observed addresses correctly instead of answering from a stale
/// decision.
public struct NameAddressAssociations: Sendable {
    /// The bounds. Every one of them exists to keep an attacker — or a busy
    /// CDN — from turning the filter into an unbounded record of where the
    /// user has been.
    public struct Limits: Hashable, Sendable {
        /// How long an association is trusted. Short, because DNS answers go
        /// stale and a stale association is how an address-only flow gets
        /// misattributed. Two minutes comfortably covers the gap between a
        /// name-carrying flow and an address-only flow to the same host.
        public var lifetime: TimeInterval

        /// The most addresses held at once. Reaching it evicts the
        /// least-recently-observed address.
        public var maximumAddresses: Int

        /// The most names held for one address. Reaching it evicts that
        /// address's least-recently-observed name.
        public var maximumNamesPerAddress: Int

        public init(
            lifetime: TimeInterval = 120,
            maximumAddresses: Int = 2048,
            maximumNamesPerAddress: Int = 8
        ) {
            self.lifetime = lifetime
            self.maximumAddresses = maximumAddresses
            self.maximumNamesPerAddress = maximumNamesPerAddress
        }
    }

    private struct Entry {
        /// Names observed for this address, each with the instant it was last
        /// observed. Small by construction — see `maximumNamesPerAddress`.
        var names: [(name: String, observedAt: Date)]
        var previous: FlowAddress?
        var next: FlowAddress?
    }

    public let limits: Limits
    private var entries: [FlowAddress: Entry] = [:]
    // Intrusive recency list, so capacity pressure never sorts or scans the
    // address table under the provider lock.
    private var oldest: FlowAddress?
    private var newest: FlowAddress?

    public init(limits: Limits = Limits()) {
        self.limits = limits
    }

    /// How many addresses the table is holding, including any whose lifetime
    /// has run out but which have not been reclaimed yet. A memory gauge, and
    /// a count rather than a listing: nothing on this type hands out the
    /// addresses or names it holds.
    public var addressCount: Int { entries.count }

    /// Records that `hostname` was seen on a flow to `address`.
    public mutating func record(hostname: String, address: FlowAddress, now: Date) {
        guard limits.maximumAddresses > 0, limits.maximumNamesPerAddress > 0 else { return }
        let name = hostname.lowercased()
        var entry = unlink(address) ?? Entry(names: [])
        if let index = entry.names.firstIndex(where: { $0.name == name }) {
            entry.names.remove(at: index)
        }
        entry.names.append((name: name, observedAt: now))
        if entry.names.count > limits.maximumNamesPerAddress { entry.names.removeFirst() }

        entry.previous = newest
        entry.next = nil
        if let newest { entries[newest]?.next = address } else { oldest = address }
        newest = address
        entries[address] = entry
        if entries.count > limits.maximumAddresses, let oldest { unlink(oldest) }
    }

    @discardableResult
    private mutating func unlink(_ address: FlowAddress) -> Entry? {
        guard let entry = entries.removeValue(forKey: address) else { return nil }
        if let previous = entry.previous {
            entries[previous]?.next = entry.next
        } else {
            oldest = entry.next
        }
        if let next = entry.next {
            entries[next]?.previous = entry.previous
        } else {
            newest = entry.previous
        }
        return entry
    }

    /// The unexpired names observed for `address`, or an empty array when the
    /// filter has no evidence about it.
    public func names(for address: FlowAddress, now: Date) -> [String] {
        guard let entry = entries[address] else { return [] }
        return entry.names.filter { now.timeIntervalSince($0.observedAt) < limits.lifetime }
            .map(\.name)
    }

    /// Drops everything past its lifetime.
    ///
    /// Exposed so a caller can age the
    /// table out on an idle sweep rather than holding memory for as long as
    /// nothing happens. It is a memory concern only: an expired association can
    /// never attribute a flow, because ``names(for:now:)`` filters by lifetime.
    public mutating func evictExpired(now: Date) {
        for (address, entry) in entries {
            let live = entry.names.filter {
                now.timeIntervalSince($0.observedAt) < limits.lifetime
            }
            if live.isEmpty {
                unlink(address)
            } else if live.count != entry.names.count {
                entries[address]?.names = live
            }
        }
    }

    /// Forgets everything. Used when the filter disarms: a disarmed filter
    /// holds no memory of any traffic it saw while it was armed.
    public mutating func removeAll() {
        entries.removeAll(keepingCapacity: false)
        oldest = nil
        newest = nil
    }
}
