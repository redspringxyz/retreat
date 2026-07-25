#!/usr/bin/env bash
#
# Generates the Sparkle EdDSA update-signing key pair — once, on the release
# machine (ADR 0008, ticket 0015/0016).
#
#   SPARKLE_BIN=~/Downloads/Sparkle-2.x/bin ./Scripts/sparkle-keys.sh
#
# **This script deliberately writes nothing into the repository.** Sparkle's
# `generate_keys` stores the private key in the login keychain and prints the
# public key; the public key goes into the built app's Info.plist at release
# time (Scripts/release.sh reads it from RETREAT_SPARKLE_PUBLIC_KEY), and the
# private key never leaves the keychain of the Mac that makes releases.
#
# Key custody, stated plainly, because losing this wrong is unrecoverable:
#
#   * Whoever holds the private key can publish something every installed
#     Retreat will accept as an update — including a build with the Commitment
#     rules removed. It is as sensitive as the Developer ID certificate.
#   * If it is lost, no future release can be signed for existing installs.
#     Recovery means shipping a new public key inside a build people install by
#     hand. Export a backup (`generate_keys -x`) to an encrypted, offline
#     medium and store it the way the Developer ID private key is stored.
#   * Forks must generate their own (ADR 0019). Retreat's official signing
#     identity and update key do not extend to modified distributions.
#
# Sparkle is not vendored yet, so this script only drives the tool that ships
# with Sparkle; point SPARKLE_BIN at the `bin` directory of a Sparkle release
# download.

set -euo pipefail

if [[ -z "${SPARKLE_BIN:-}" || ! -x "$SPARKLE_BIN/generate_keys" ]]; then
	cat >&2 <<'MESSAGE'
error: SPARKLE_BIN is not set to a directory containing Sparkle's generate_keys.

  1. Download a Sparkle 2 release from https://github.com/sparkle-project/Sparkle/releases
  2. Unpack it, then re-run:
       SPARKLE_BIN=/path/to/Sparkle/bin ./Scripts/sparkle-keys.sh

Nothing has been generated and nothing has been written.
MESSAGE
	exit 1
fi

if security find-generic-password -s "https://sparkle-project.org" >/dev/null 2>&1; then
	cat >&2 <<'MESSAGE'
error: a Sparkle signing key already exists in this login keychain.

Generating a second one would orphan every Retreat already installed against
the first. To read the existing public key instead:

    "$SPARKLE_BIN/generate_keys" -p

Nothing has been generated.
MESSAGE
	exit 1
fi

"$SPARKLE_BIN/generate_keys"

cat <<'MESSAGE'

Next:
  * Copy the printed public key into your release environment:
        export RETREAT_SPARKLE_PUBLIC_KEY='<the printed key>'
    Scripts/release.sh writes it into the built app's Info.plist as SUPublicEDKey.
  * Export an encrypted backup of the PRIVATE key and store it offline:
        "$SPARKLE_BIN/generate_keys" -x retreat-sparkle-private-key.txt
    Then move that file off this Mac. Never commit it.
MESSAGE
