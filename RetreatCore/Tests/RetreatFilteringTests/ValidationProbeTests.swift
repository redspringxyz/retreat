import Foundation
import RetreatCore
import Testing

@testable import RetreatFiltering

/// Ticket 0007's ephemeral validation probe, from the provider's side.
///
/// The probe exists so the daemon can prove the *real* filter path drops a
/// controlled domain. Two properties matter more than anything else here, and
/// both are about what it must **not** do: it may never appear in the
/// Commitment's Scope, and it may never outlive its own window.
@Suite("The ephemeral validation probe (ticket 0007)")
struct ValidationProbeTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func domain(_ name: String) throws -> Domain {
        try #require(Domain(name))
    }

    @Test("The probed domain is dropped while the probe is live")
    func probedDomainIsDropped() throws {
        let directive = EnforcementDirective(
            scope: nil,
            validation: ValidationProbe(
                domain: try domain("old.blocktest.retreat.computer"),
                expiresAt: now.addingTimeInterval(20)
            ),
            publishedAt: now
        )
        let classifier = FlowClassifier(directive: directive, now: now)

        let probed = classifier.classifyNewFlow(
            FlowEvidence(remoteHostname: "old.blocktest.retreat.computer"), now: now)
        #expect(probed.attribution == .scoped)
        #expect(probed.disposition == .drop)
    }

    @Test("The control sibling is left alone, so a passing probe is not a dead network")
    func controlSiblingIsUntouched() throws {
        let directive = EnforcementDirective(
            scope: nil,
            validation: ValidationProbe(
                domain: try domain("old.blocktest.retreat.computer"),
                expiresAt: now.addingTimeInterval(20)
            ),
            publishedAt: now
        )
        let classifier = FlowClassifier(directive: directive, now: now)

        let control = classifier.classifyNewFlow(
            FlowEvidence(remoteHostname: "new.blocktest.retreat.computer"), now: now)
        #expect(control.attribution == .unscoped)
        #expect(control.disposition == .allowAndRelease)
    }

    @Test("The probe never reaches the Commitment's Scope")
    func theEntryIsNotPartOfTheScope() throws {
        let scope = Scope(generation: 4, domains: [try domain("reddit.com")])
        let directive = EnforcementDirective(
            scope: scope,
            validation: ValidationProbe(
                domain: try domain("old.blocktest.retreat.computer"),
                expiresAt: now.addingTimeInterval(20)
            ),
            publishedAt: now
        )

        // The Scope the daemon publishes — and therefore the Scope every
        // surface renders (ui-spec §9) — is exactly what the user committed to.
        #expect(directive.scope == scope)
        #expect(directive.generation == 4)
        #expect(!directive.scope!.domains.contains(try domain("old.blocktest.retreat.computer")))

        // Both are enforced, because proving the path means really dropping the
        // probed domain.
        #expect(
            directive.enforcedDomains(at: now)
                == [try domain("reddit.com"), try domain("old.blocktest.retreat.computer")])
    }

    @Test("An expired entry stops being enforced without anyone republishing")
    func anExpiredEntryStopsBeingEnforced() throws {
        let directive = EnforcementDirective(
            scope: nil,
            validation: ValidationProbe(
                domain: try domain("old.blocktest.retreat.computer"),
                expiresAt: now.addingTimeInterval(20)
            ),
            publishedAt: now
        )
        let classifier = FlowClassifier(directive: directive, now: now)

        // The daemon that lent the probe has gone away without withdrawing it —
        // crashed, killed, restarted. The provider must not keep dropping the
        // domain forever on the strength of a directive nobody is maintaining.
        let after = now.addingTimeInterval(21)
        #expect(!directive.isEnforcing(at: after))
        let late = classifier.classifyNewFlow(
            FlowEvidence(remoteHostname: "old.blocktest.retreat.computer"), now: after)
        #expect(late.disposition == .allowAndRelease)
    }

    @Test("A probe cannot be lent for longer than the validation window")
    func theWindowIsBounded() throws {
        let probe = ValidationProbe(
            domain: try domain("old.blocktest.retreat.computer"),
            lentAt: now,
            duration: 60 * 60
        )
        #expect(probe.expiresAt == now.addingTimeInterval(ValidationProbe.maximumDuration))
    }

    @Test("A directive written before ticket 0007 decodes with no entry")
    func earlierDirectivesStillDecode() throws {
        let json = Data(
            """
            {"publishedAt": 800000000, "scope": {"generation": 2, "domains": ["reddit.com"]}}
            """.utf8)
        let decoded = try JSONDecoder().decode(EnforcementDirective.self, from: json)
        #expect(decoded.validation == nil)
        #expect(decoded.generation == 2)
    }
}

extension ValidationProbeTests {
    @Test("The diagnostic hostname alone cannot block an unnamed connection to its shared IP")
    func diagnosticDoesNotBlockSharedAddress() throws {
        let probe = ValidationProbe(
            domain: try domain("old.blocktest.retreat.computer"), lentAt: now)
        let classifier = FlowClassifier(
            directive: .init(scope: nil, validation: probe, publishedAt: now), now: now)
        let address = FlowAddress("192.0.2.8")
        let named = FlowEvidence(remoteHostname: probe.domain.name, remoteAddress: address)
        #expect(classifier.classifyNewFlow(named, now: now).disposition == .drop)
        let unnamed = FlowEvidence(remoteAddress: address)
        #expect(classifier.classifyNewFlow(unnamed, now: now).disposition != .drop)
    }
}
