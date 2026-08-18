import Foundation
import RetreatCore
import Testing

@testable import RetreatAuthority

/// The one decidable part of the real connection layer: whether a response
/// actually came from the controlled host.
///
/// Nothing here touches the network. Reaching `blocktest.retreat.computer` needs a
/// network CI does not guarantee, and observing a drop needs a signed,
/// human-approved system extension no test process has — both belong to the
/// manual checklist, not to `swift test`.
@Suite("Reading a probe response (ticket 0007)")
struct URLSessionDiagnosticConnectorTests {
    let probed = ValidationDomains.blocktest.probed
    let control = ValidationDomains.blocktest.control

    @Test("The controlled host answering as itself is the only 'answered'")
    func theControlledHostAnsweringAsItself() {
        let body = Data("ok new.blocktest.retreat.computer".utf8)
        #expect(
            URLSessionDiagnosticConnector.outcome(forStatusCode: 200, body: body, expecting: control)
                == .answered)
    }

    @Test("Trailing whitespace does not change the answer")
    func trailingWhitespaceIsTolerated() {
        let body = Data("ok new.blocktest.retreat.computer\n".utf8)
        #expect(
            URLSessionDiagnosticConnector.outcome(forStatusCode: 200, body: body, expecting: control)
                == .answered)
    }

    @Test("A 200 from something else is not the controlled host")
    func aCaptivePortalIsNotTheControlledHost() {
        // The failure this check exists for: a portal or interception proxy
        // answering 200 for everything would otherwise read as a healthy
        // network and let an intercepted probe pass.
        let body = Data("<html>Sign in to continue</html>".utf8)
        #expect(
            URLSessionDiagnosticConnector.outcome(forStatusCode: 200, body: body, expecting: control)
                == .answeredByAnotherHost)
    }

    @Test("The other controlled hostname's answer does not count")
    func asiblingsAnswerDoesNotCount() {
        // Both names are one origin on shared addresses, so a coalesced or
        // misrouted connection could answer for the wrong one. The body names
        // the host, so that is caught rather than counted as a pass.
        let body = Data("ok new.blocktest.retreat.computer".utf8)
        #expect(
            URLSessionDiagnosticConnector.outcome(forStatusCode: 200, body: body, expecting: probed)
                == .answeredByAnotherHost)
    }

    @Test("A non-200 is not the controlled host answering")
    func aNon200IsNotAnAnswer() {
        for status in [204, 301, 403, 404, 502, 503] {
            #expect(
                URLSessionDiagnosticConnector.outcome(
                    forStatusCode: status,
                    body: Data("ok new.blocktest.retreat.computer".utf8),
                    expecting: control
                ) == .answeredByAnotherHost)
        }
    }

    @Test("An empty body is not an answer")
    func anEmptyBodyIsNotAnAnswer() {
        #expect(
            URLSessionDiagnosticConnector.outcome(
                forStatusCode: 200, body: Data(), expecting: control) == .answeredByAnotherHost)
    }
}
