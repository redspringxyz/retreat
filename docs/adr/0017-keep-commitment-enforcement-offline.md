# Keep Commitment enforcement offline

Maintaining, validating a running Commitment's health, and expiring a Commitment
must work without a Retreat server or an internet connection. Retreat may use
the network for update checks and controlled enforcement diagnostics, but loss
or blocking of those services must never weaken enforcement of a Commitment
that is already running. The local Mac remains the sole authority for active
Commitment state.

**Carve-out: the pre-activation enforcement check (amended 2026-07-25).**
*Starting* a Commitment is deliberately excluded from the offline guarantee. A
Commitment cannot be activated until the end-to-end enforcement validation has
recently proven that the real filter path drops a controlled domain (ADR 0014,
issue #15: "a failed current-path validation refuses activation"; ui-spec §8),
and that check requires the network by construction. A Mac that is offline is
therefore refused activation — with the cause named — rather than permitted to
start a Commitment on unproven enforcement, which is the failure ADR 0014
exists to prevent. Once a Commitment is running, this carve-out does not apply:
losing the diagnostic service can only change what Retreat *says* (Degraded,
per ADR 0018), never what it enforces.

Decided on issue #23 after ticket 0007 surfaced the tension; the options and
reasoning are recorded in `docs/enforcement/validation.md` § "Open tension"
(now settled by this amendment).
