# Defer updates during active Commitments

Retreat may discover, download, and stage an update while a Commitment is active, but it must not install the update or replace application, daemon, or system-extension components until the Commitment expires. Deferring installation avoids introducing an enforcement gap or tampering path, and the v1 24-hour cap bounds the delay.
