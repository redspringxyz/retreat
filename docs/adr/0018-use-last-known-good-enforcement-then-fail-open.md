# Use last-known-good enforcement, then fail open

If Retreat cannot load or verify an active Commitment's current Scope, it will continue enforcing and attempt to restore the last-known-good valid copy. Only when no valid Scope can be recovered will Retreat fail open rather than risk blocking all external internet traffic. It must then mark the Commitment Degraded prominently, send one notification, avoid claiming that blocking is healthy, and keep attempting recovery until the End Time. This safety choice accepts that deliberately destroying every verifiable Scope copy may become a technical bypass.

Retreat will not categorically ban VPNs. Before activation it will test enforcement through the current network path, and it will revalidate after material VPN or network-path changes during a Commitment. A failed revalidation enters the same Degraded recovery path.
