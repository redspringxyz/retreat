# Anchor Commitments against clock changes

Retreat v1 will offer duration-based Commitments only. A Commitment consumes its remaining duration while macOS is running, including system sleep, but not while the Mac is powered off. Its End Time is therefore a projection that may move later after shutdown rather than a fixed calendar instant.

Changing the system clock or time zone must never shorten an active Commitment. Retreat will favor that resistance guarantee over counting powered-off time because macOS exposes no offline, reboot-persistent monotonic clock that an unmanaged local administrator cannot manipulate. After restart, Retreat will resume from at least the last durably recorded remaining duration rather than trust a favorable wall-clock change.
