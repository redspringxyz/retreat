#!/usr/bin/env bash
#
# Writes the Sparkle appcast <item> for a built release (ticket 0015/0016).
#
#   ./Scripts/appcast-entry.sh dist/Retreat-1.0.dmg 1.0 1
#
# Called by Scripts/release.sh; runnable on its own against any signed disk
# image. It writes dist/appcast-item.xml and prints it. It never uploads
# anything and never touches the hosted feed: publishing is a human step —
# Scripts/publish-appcast.sh — and the private EdDSA key lives outside this
# repository (see Scripts/sparkle-keys.sh).
#
# The EdDSA signature needs Sparkle's `sign_update` tool, which arrives with the
# Sparkle distribution rather than with Retreat. Point SPARKLE_BIN at the
# directory holding it. Without it the entry is written with the signature left
# as a placeholder and a loud warning: an appcast item without a valid
# sparkle:edSignature will be rejected by every Sparkle client, which is the
# behaviour we want from a half-finished release.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

DMG="${1:?usage: appcast-entry.sh <dmg> <version> <build>}"
VERSION="${2:?usage: appcast-entry.sh <dmg> <version> <build>}"
BUILD_NUMBER="${3:?usage: appcast-entry.sh <dmg> <version> <build>}"

[[ -f "$DMG" ]] || {
	echo "error: no disk image at $DMG" >&2
	exit 1
}

# The default download host: the disk image lives beside the feed in the R2
# bucket, uploaded by Scripts/publish-appcast.sh. It moved there from GitHub
# release assets on 2026-07-29: the repository is private, and a private
# repository's release assets answer 404 to the anonymous download every
# installed Sparkle makes. GitHub Releases stays the tag-and-notes record,
# and becomes a working mirror if the repository goes public — recorded in
# docs/distribution.md § Update feed hosting.
DOWNLOAD_BASE="${RETREAT_DOWNLOAD_BASE:-https://updates.retreat.redspring.xyz}"

LENGTH="$(stat -f%z "$DMG")"
PUBLISHED="$(date -u '+%a, %d %b %Y %H:%M:%S +0000')"
SIGNATURE="REPLACE-ME-no-sign_update-available"

if [[ -n "${SPARKLE_BIN:-}" && -x "$SPARKLE_BIN/sign_update" ]]; then
	# sign_update prints the attributes ready to paste, e.g.
	#   sparkle:edSignature="…" length="…"
	SIGNED="$("$SPARKLE_BIN/sign_update" "$DMG")"
	SIGNATURE="$(sed -E 's/.*sparkle:edSignature="([^"]*)".*/\1/' <<<"$SIGNED")"
else
	echo "warning: SPARKLE_BIN/sign_update not found — the entry below is NOT signed" >&2
	echo "         and no Sparkle client will accept it. See docs/distribution.md." >&2
fi

OUT="$ROOT/dist/appcast-item.xml"
mkdir -p "$ROOT/dist"
cat >"$OUT" <<XML
<item>
    <title>Retreat $VERSION</title>
    <pubDate>$PUBLISHED</pubDate>
    <sparkle:version>$BUILD_NUMBER</sparkle:version>
    <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
    <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
    <sparkle:releaseNotesLink>https://github.com/redspringxyz/retreat/releases/tag/v$VERSION</sparkle:releaseNotesLink>
    <enclosure
        url="$DOWNLOAD_BASE/$(basename "$DMG")"
        length="$LENGTH"
        type="application/octet-stream"
        sparkle:edSignature="$SIGNATURE" />
</item>
XML

cat "$OUT"
echo
echo "Written to $OUT. Paste it into the hosted appcast.xml and publish the disk"
echo "image as the matching GitHub release asset — neither is done for you."
