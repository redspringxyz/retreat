import Foundation
import Testing

@testable import RetreatIPC

/// ADR 0004's one-way rule is only as strong as the daemon's vocabulary. These
/// tests enumerate the actual XPC surface — the Objective-C protocols the
/// runtime exposes, which is what any process can address — and fail if a word
/// for weakening a Commitment ever appears in it.
@Suite("The daemon's XPC surface cannot weaken a Commitment (ADR 0004)")
struct ProtocolSurfaceTests {
    /// Every selector on an `@objc` protocol, required and optional, instance
    /// and class.
    static func selectors(ofProtocolNamed name: String) -> [String] {
        guard let proto = NSProtocolFromString(name) else {
            Issue.record("No Objective-C protocol named \(name) is visible to the runtime.")
            return []
        }
        var names: [String] = []
        for isRequired in [true, false] {
            for isInstance in [true, false] {
                var count: UInt32 = 0
                guard
                    let descriptions = protocol_copyMethodDescriptionList(
                        proto, isRequired, isInstance, &count
                    )
                else { continue }
                defer { free(descriptions) }
                for index in 0..<Int(count) {
                    if let selector = descriptions[index].name {
                        names.append(NSStringFromSelector(selector))
                    }
                }
            }
        }
        return names
    }

    /// Splits a selector into lowercase words so `extend` is never mistaken for
    /// the forbidden verb `end`.
    static func words(in selector: String) -> [String] {
        var words: [String] = []
        var current = ""
        for character in selector {
            if character.isUppercase {
                if !current.isEmpty { words.append(current.lowercased()) }
                current = String(character)
            } else if character == ":" || character == "_" {
                if !current.isEmpty { words.append(current.lowercased()) }
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { words.append(current.lowercased()) }
        return words
    }

    @Test("The daemon protocol has exactly the enumerated operations, and no others")
    func daemonProtocolIsExactlyTheEnumeratedSurface() {
        let selectors = Self.selectors(ofProtocolNamed: "RetreatDaemonXPCProtocol")
        #expect(selectors.count == DaemonOperation.allCases.count)

        // Each operation appears once, and every selector belongs to one.
        for operation in DaemonOperation.allCases {
            let matches = selectors.filter { $0.hasPrefix(operation.rawValue) }
            #expect(matches.count == 1, "Expected exactly one selector for \(operation.rawValue)")
        }
        let accountedFor = selectors.filter { selector in
            DaemonOperation.allCases.contains { selector.hasPrefix($0.rawValue) }
        }
        #expect(
            accountedFor.count == selectors.count,
            "Unaccounted selectors: \(Set(selectors).subtracting(accountedFor))"
        )
    }

    @Test("No daemon operation names a weakening verb")
    func noWeakeningVerbsInTheEnumeratedOperations() {
        for operation in DaemonOperation.allCases {
            let verbs = Set(Self.words(in: operation.rawValue))
            let forbidden = verbs.intersection(DaemonOperation.forbiddenVerbs)
            #expect(forbidden.isEmpty, "\(operation.rawValue) names \(forbidden)")
        }
    }

    @Test("No selector on either XPC protocol names a weakening verb")
    func noWeakeningVerbsOnTheWireSurface() {
        let selectors =
            Self.selectors(ofProtocolNamed: "RetreatDaemonXPCProtocol")
            + Self.selectors(ofProtocolNamed: "RetreatDaemonClientXPCProtocol")
        #expect(!selectors.isEmpty)

        for selector in selectors {
            let verbs = Set(Self.words(in: selector))
            let forbidden = verbs.intersection(DaemonOperation.forbiddenVerbs)
            #expect(forbidden.isEmpty, "\(selector) names \(forbidden)")
        }
    }

    @Test("Word splitting does not mistake extend for end")
    func wordSplittingIsPreciseEnoughToTrust() {
        let extendSelector = Self.words(in: "extendWithRequest:reply:")
        #expect(extendSelector == ["extend", "with", "request", "reply"])
        #expect(Self.words(in: "stopCommitment") == ["stop", "commitment"])
        #expect(DaemonOperation.forbiddenVerbs.contains("end"))
        #expect(
            Set(Self.words(in: "extend")).intersection(DaemonOperation.forbiddenVerbs).isEmpty
        )
    }

    @Test("A hypothetical weakening selector would be caught")
    func theCheckActuallyCatchesSomething() {
        // Guards the guard: if the verb list or the splitter regressed, the
        // tests above could pass vacuously.
        for candidate in ["stopCommitment", "shortenEndTimeTo:", "removeWebsitesFromScope:"] {
            let verbs = Set(Self.words(in: candidate))
            #expect(!verbs.intersection(DaemonOperation.forbiddenVerbs).isEmpty)
        }
    }

    @Test("The client callback surface only receives status")
    func clientProtocolIsInspectionOnly() {
        let selectors = Self.selectors(ofProtocolNamed: "RetreatDaemonClientXPCProtocol")
        #expect(selectors == ["daemonStatusChangedWithStatus:"])
    }
}
