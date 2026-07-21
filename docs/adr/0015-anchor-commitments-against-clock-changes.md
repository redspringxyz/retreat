# Anchor Commitments against clock changes

A duration-based Commitment measures real elapsed time, including system sleep and time while the Mac is powered off, while an explicitly chosen date and time becomes a fixed absolute instant at activation. Changing the system clock or time zone must never shorten an active Commitment. A time-zone change may change the local representation of its End Time but not the instant when it expires. The implementation must validate a reboot-resistant timing strategy rather than trusting mutable wall-clock time alone.
