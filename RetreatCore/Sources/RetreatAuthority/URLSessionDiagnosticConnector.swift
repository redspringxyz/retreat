import Foundation
import RetreatCore

/// The real connection layer: one HTTPS request per probe, through the ordinary
/// network stack, so the content filter sees it exactly as it sees a browser's.
///
/// **Nothing here is covered by `swift test`.** Reaching
/// `blocktest.retreat.computer` needs a network CI does not guarantee, and
/// observing a *drop* needs a signed, human-approved system extension that no
/// test process has. What is covered is ``outcome(forStatusCode:body:expecting:)``
/// — the rule that decides whether the controlled host really answered — and
/// the verdict table in ``EnforcementValidator``. The rest is established by the
/// manual checklist in `docs/enforcement/validation.md`.
public struct URLSessionDiagnosticConnector: DiagnosticConnecting {
    /// The scheme is fixed. A plaintext probe would be trivially answerable by
    /// anything on the path, and the point of the check is to learn something
    /// about *this* host.
    private static let scheme = "https"

    public init() {}

    public func connect(to domain: Domain, timeout: TimeInterval) async
        -> DiagnosticConnectionOutcome
    {
        guard let url = URL(string: "\(Self.scheme)://\(domain.name)/") else {
            return .connectionFailed
        }

        // A fresh ephemeral session per probe, invalidated straight after.
        //
        // **Not an optimisation — a correctness requirement.** The probed host
        // and the control host are siblings on shared addresses, so a shared
        // session could serve the second request over a connection already
        // established for the first. HTTP/2 coalesces exactly that way when one
        // certificate covers both names. A pooled connection is not a *new*
        // flow, the filter never gets to judge it, and the check would report
        // "not dropped" about traffic the filter never saw. A per-probe session
        // makes each attempt open its own connection.
        //
        // Ephemeral also means nothing is written down: no cache, no cookies,
        // no credentials (ADR 0011).
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        // One connection, one request: keeping it alive would only invite the
        // reuse the fresh session exists to prevent.
        configuration.httpMaximumConnectionsPerHost = 1
        let session = URLSession(
            configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = timeout

        var receivedResponse = false
        do {
            let (bytes, response) = try await session.bytes(for: request)
            receivedResponse = true
            var data = Data()
            for try await byte in bytes {
                guard data.count < 512 else {
                    bytes.task.cancel()
                    return .answeredByAnotherHost
                }
                data.append(byte)
            }
            guard let http = response as? HTTPURLResponse else { return .answeredByAnotherHost }
            return Self.outcome(forStatusCode: http.statusCode, body: data, expecting: domain)
        } catch {
            return Self.outcome(for: error, receivedResponse: receivedResponse)
        }
    }

    static func outcome(for error: any Error, receivedResponse: Bool = false) -> DiagnosticConnectionOutcome {
        if error is CancellationError { return .cancelled }
        guard let error = error as? URLError else { return .connectionFailed }
        if error.code == .cancelled { return .cancelled }
        // A partial HTTP response proves the request got through. On macOS
        // 15.7.7 a filter drop before TLS surfaced as networkConnectionLost
        // (-1005). Only the full repeated challenge can establish a pass.
        guard !receivedResponse else { return .connectionFailed }
        switch error.code {
        case .cannotConnectToHost, .networkConnectionLost: return .connectionRejected
        default: return .connectionFailed
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    /// Whether a response really came from the controlled host.
    ///
    /// The origin answers `ok <hostname>` and nothing else, so the body is a
    /// cheap proof of identity. Checking it is what stops a captive portal or
    /// interception proxy — which answers 200 for everything — from reading as
    /// a healthy network and turning an intercepted probe into a pass.
    public static func outcome(
        forStatusCode statusCode: Int,
        body: Data,
        expecting domain: Domain
    ) -> DiagnosticConnectionOutcome {
        guard statusCode == 200 else { return .answeredByAnotherHost }
        let text = String(decoding: body, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text == expectedBody(for: domain) ? .answered : .answeredByAnotherHost
    }

    /// What `Infra/blocktest`'s Worker returns for a given hostname.
    public static func expectedBody(for domain: Domain) -> String {
        "ok \(domain.name)"
    }
}
