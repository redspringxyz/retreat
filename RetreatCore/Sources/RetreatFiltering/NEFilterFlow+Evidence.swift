#if canImport(NetworkExtension)

    import Foundation
    import Network
    import NetworkExtension

    extension FlowEvidence {
        /// Reads the evidence a `NEFilterFlow` carries.
        ///
        /// Kept in this package, next to the rules that consume it, so the one
        /// place that decides what counts as evidence is compiled and reviewed
        /// with them rather than buried in the extension target.
        ///
        /// Three sources, strongest first:
        ///
        /// - `NEFilterFlow.URL` — WebKit flows carry a full request URL.
        /// - `NEFilterSocketFlow.remoteHostname` — set for flows created with
        ///   Network.framework or `URLSession`, which is most modern traffic
        ///   from browsers, native clients and command-line tools.
        /// - `NEFilterSocketFlow.remoteFlowEndpoint` — an address, and for a
        ///   `.name` endpoint a hostname too. A BSD-socket client that resolved
        ///   its own name gives only the address; that is the case the
        ///   evidence-bounded policy exists for.
        ///
        /// Nothing here reads flow *contents*. The provider looks at who a
        /// connection is to, never at what is being said.
        ///
        /// **Narrower than ticket 0005's wording**, which offers "observed DNS
        /// answers / `NEFilterFlow` metadata" as association sources. Only the
        /// metadata half is available: a `NEFilterDataProvider` is not on the
        /// resolver path and never sees a DNS answer. Reading answers would
        /// need a second provider — a `NEDNSProxyProvider` — which is a much
        /// larger surface, a second thing for a human to approve, and a
        /// component that would see every name this Mac looks up whether or not
        /// it is in Scope. That is a poor trade against ADR 0011, so
        /// associations come only from Retreat's own observation of this Mac's
        /// flows: a flow that carries both a hostname and an address teaches
        /// the pair. A flow whose endpoint is a `.name` teaches nothing,
        /// because it supplies no address to associate.
        public init(flow: NEFilterFlow) {
            var hostname = flow.url?.host
            var address: FlowAddress?

            if let socketFlow = flow as? NEFilterSocketFlow {
                hostname = hostname ?? socketFlow.remoteHostname
                if case .hostPort(host: let host, port: _) = socketFlow.remoteFlowEndpoint {
                    switch host {
                    case .ipv4(let value): address = FlowAddress("\(value)")
                    case .ipv6(let value): address = FlowAddress("\(value)")
                    case .name(let name, _): hostname = hostname ?? name
                    @unknown default: break
                    }
                }
            }

            self.init(remoteHostname: hostname, remoteAddress: address)
        }
    }

#endif
