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
        /// address's least-recently-observed name — which is safe in the
        /// honest direction: losing names can only move an address from
        /// `scoped` toward `ambiguous` or `unattributed`, never the reverse.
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
        var lastObservedAt: Date
    }

    public let limits: Limits
    private var entries: [FlowAddress: Entry] = [:]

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
        let name = hostname.lowercased()
        var entry = entries[address] ?? Entry(names: [], lastObservedAt: now)
        entry.lastObservedAt = now

        if let index = entry.names.firstIndex(where: { $0.name == name }) {
            entry.names[index].observedAt = now
        } else {
            entry.names.append((name: name, observedAt: now))
            if entry.names.count > limits.maximumNamesPerAddress {
                entry.names.sort { $0.observedAt < $1.observedAt }
                entry.names.removeFirst(entry.names.count - limits.maximumNamesPerAddress)
            }
        }

        entries[address] = entry

        // Reclaiming runs only under capacity pressure, not on every flow.
        // Sweeping the whole table on each record would put an O(entries) scan
        // inside ``FlowClassifier``'s hot-path lock, against the ≤5% throughput
        // budget in issue #15 — and it would buy nothing, because an expired
        // association is already unreachable: ``names(for:now:)`` filters by
        // lifetime on the way out, so nothing past its lifetime can attribute a
        // flow whether it has been reclaimed or not.
        if entries.count > limits.maximumAddresses {
            evictExpired(now: now)
            evictOverflow()
        }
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
    /// Called under capacity pressure, and exposed so a caller can also age the
    /// table out on an idle sweep rather than holding memory for as long as
    /// nothing happens. It is a memory concern only: an expired association can
    /// never attribute a flow, because ``names(for:now:)`` filters by lifetime.
    public mutating func evictExpired(now: Date) {
        for (address, entry) in entries {
            let live = entry.names.filter {
                now.timeIntervalSince($0.observedAt) < limits.lifetime
            }
            if live.isEmpty {
                entries[address] = nil
            } else if live.count != entry.names.count {
                entries[address] = Entry(names: live, lastObservedAt: entry.lastObservedAt)
            }
        }
    }

    /// Forgets everything. Used when the filter disarms: a disarmed filter
    /// holds no memory of any traffic it saw while it was armed.
    public mutating func removeAll() {
        entries.removeAll(keepingCapacity: false)
    }

    private mutating func evictOverflow() {
        guard entries.count > limits.maximumAddresses else { return }
        let ordered = entries.sorted { $0.value.lastObservedAt < $1.value.lastObservedAt }
        for (address, _) in ordered.prefix(entries.count - limits.maximumAddresses) {
            entries[address] = nil
        }
    }
}
