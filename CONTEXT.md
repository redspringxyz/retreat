# Retreat

Retreat helps Mac users deliberately make distracting websites unavailable for a chosen period of time.

## Language

**Website**:
A unique domain the user has added to Retreat, optionally assigned to one or more Groups. A Website represents system-wide access to the entire domain and its subdomains, regardless of which application initiates the connection.
_Avoid_: Domain rule, entry

**Group**:
A user-defined collection of Websites that can be selected when starting a Commitment. A Website can belong to more than one Group.
_Avoid_: Tag, Category, Block List

**Commitment**:
A deliberately activated period, ending at a finite End Time, during which Retreat keeps the chosen Websites unavailable within its stated resistance boundary. Once active, a Commitment can only be made stricter, and Retreat permits only one active Commitment at a time.
_Avoid_: Active block, lock, focus session

**Scope**:
The concrete set of Websites made unavailable by a Commitment. It is resolved when the Commitment starts, remains independent of later Website and Group edits, and may grow but never shrink while active.
_Avoid_: Snapshot, selection, Block List

**End Time**:
The projected date and time when a Commitment expires, derived in v1 from a chosen duration. It may move later after the Mac is powered off because powered-off time does not consume the Commitment's remaining duration.
_Avoid_: Timer, deadline

**Degraded**:
The state of an active Commitment when Retreat cannot verify that its full Scope is being enforced.
_Avoid_: Failed, disabled, inactive
