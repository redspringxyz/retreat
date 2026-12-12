#!/usr/bin/env bash
#
# Publishes the appcast: merges dist/appcast-item.xml into the hosted feed and
# uploads the result to the R2 bucket behind
# https://updates.retreat.computer/appcast.xml.
#
#   ./Scripts/publish-appcast.sh            # show what will ship, then ask
#   ./Scripts/publish-appcast.sh --initialize  # first publication, requires HTTP 404
#   ./Scripts/publish-appcast.sh --yes      # no prompt (CI or a sure hand)
#
# This is the one deliberate step between a built release and every installed
# Retreat updating itself, so it stays a separate script a human runs rather
# than a tail of release.sh: the feed is the thing the EdDSA key custody notes
# call "publish something every installed Retreat will accept", and nothing
# should reach it as a side effect.
#
# What it refuses:
#   * an item whose EdDSA signature is the placeholder appcast-entry.sh writes
#     when sign_update is missing — no Sparkle client would accept it;
#   * a version the hosted feed already carries — republishing an existing
#     version silently is how two Macs end up with different bytes for the
#     same version number;
#   * a feed-hosted disk image that is not in dist/ to upload, or an enclosure
#     on any other host that does not answer — either way, a feed must never
#     name a download an installed Retreat cannot fetch. The image itself is
#     uploaded here, download before feed, so no moment exists in which the
#     feed offers a version whose bytes are not up yet.
#
# What it needs: `wrangler` logged in to the Cloudflare account that owns the
# retreat-updates bucket, CLOUDFLARE_ACCOUNT_ID set to that account (wrangler
# can see several accounts from one login, so the owner is stated rather than
# guessed at a prompt), and `xmllint` (ships with macOS).
# RETREAT_APPCAST_BUCKET overrides the bucket.

# The pipefail rule, same as release.sh: every check consumes all of its input
# — `grep … >/dev/null`, `sed -n '1p'` — never `grep -q` or `head`, which stop
# reading and leave the producer to die of SIGPIPE (issue #86).
# DistributionTests holds every script in Scripts/ to it.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

FEED_URL="https://updates.retreat.computer/appcast.xml"
BUCKET="${RETREAT_APPCAST_BUCKET:-retreat-updates}"
ACCOUNT_ID="${CLOUDFLARE_ACCOUNT_ID:-}"

ITEM="$ROOT/dist/appcast-item.xml"
ASSUME_YES=0
INITIALIZE=0
for argument in "$@"; do
	case "$argument" in
	--yes) ASSUME_YES=1 ;;
	--initialize) INITIALIZE=1 ;;
	-h | --help)
		sed -n '3,37p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
		exit 64
		;;
	*)
		echo "error: unknown argument $argument" >&2
		exit 64
		;;
	esac
done

fail() {
	echo "error: $1" >&2
	exit 1
}

command -v wrangler >/dev/null || fail "wrangler is not installed (npm install -g wrangler), or not on PATH."
command -v xmllint >/dev/null || fail "xmllint is not available."
[[ -n "$ACCOUNT_ID" ]] || fail "CLOUDFLARE_ACCOUNT_ID is not set (the account that owns the $BUCKET bucket)."
[[ -f "$ITEM" ]] || fail "no appcast item at $ITEM.
       Scripts/release.sh writes it (via Scripts/appcast-entry.sh) when a
       release is built. Nothing here invents one."

# ------------------------------------------------------------ the new item

if grep 'REPLACE-ME' "$ITEM" >/dev/null; then
	fail "the item's EdDSA signature is the unsigned placeholder.
       appcast-entry.sh could not find sign_update when it ran. Re-run it with
       SPARKLE_BIN pointing at a Sparkle distribution's bin directory; an
       unsigned item would be rejected by every installed Retreat."
fi
grep 'sparkle:edSignature="[^"]' "$ITEM" >/dev/null ||
	fail "the item carries no sparkle:edSignature at all."

NEW_VERSION="$(sed -E -n 's/.*<sparkle:shortVersionString>(.*)<\/sparkle:shortVersionString>.*/\1/p' "$ITEM")"
NEW_BUILD="$(sed -E -n 's/.*<sparkle:version>(.*)<\/sparkle:version>.*/\1/p' "$ITEM")"
[[ -n "$NEW_VERSION" && -n "$NEW_BUILD" ]] ||
	fail "the item names no version — is $ITEM really an appcast-entry.sh product?"

DOWNLOAD_URL="$(sed -E -n 's/.*url="([^"]*)".*/\1/p' "$ITEM")"
[[ -n "$DOWNLOAD_URL" ]] || fail "the item's enclosure names no download URL."

# The disk image normally lives beside the feed in the same bucket (see
# appcast-entry.sh for why it is not a GitHub release asset), and this script
# uploads it — after the confirmation below, and before the feed that names
# it. An enclosure on any *other* host must already answer, because a feed
# that names a missing download turns every installed Retreat's next check
# into a download error dialog.
DOWNLOAD_FILE=""
if [[ "$DOWNLOAD_URL" == "https://updates.retreat.computer/"* ]]; then
	DOWNLOAD_FILE="$ROOT/dist/$(basename "$DOWNLOAD_URL")"
	[[ -f "$DOWNLOAD_FILE" ]] || fail "the item names $DOWNLOAD_URL
       but there is no $(basename "$DOWNLOAD_FILE") in dist/ to upload. Build the
       release (Scripts/release.sh) on this machine, or fetch the image it built."
else
	curl -fsSL -o /dev/null "$DOWNLOAD_URL" ||
		fail "the enclosure URL does not answer:
         $DOWNLOAD_URL
       Publish the download before publishing the feed that names it."
fi

# ------------------------------------------------------- the hosted appcast

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
CURRENT="$WORK/current.xml"
MERGED="$WORK/appcast.xml"

[[ "$NEW_BUILD" =~ ^[0-9]+$ ]] || fail "expected a numeric build number."
fetch_feed() {
    curl -sS --max-time 30 -w '%{http_code}' "$FEED_URL" -o "$1"
}
HTTP_CODE="$(fetch_feed "$CURRENT")" || fail "cannot fetch the current appcast. Nothing was uploaded."
if [[ "$HTTP_CODE" == 200 ]]; then
    echo "  fetched the hosted appcast ($FEED_URL)"
    xmllint --nonet --noout "$CURRENT" || fail "the current feed is malformed."
    [[ "$(xmllint --xpath 'count(/rss/channel)' "$CURRENT")" == 1 ]] || fail "expected one channel."
    [[ "$(xmllint --xpath "count(/rss/channel/item/*[local-name()='version' and normalize-space(.)='$NEW_BUILD'])" "$CURRENT")" == 0 ]] ||
        fail "the hosted appcast already carries build $NEW_BUILD."
elif [[ "$HTTP_CODE" == 404 && "$INITIALIZE" == 1 ]]; then
	echo "  no hosted appcast yet — starting a fresh feed"
	cat >"$CURRENT" <<-'SKELETON'
		<?xml version="1.0" encoding="utf-8"?>
		<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
		    <channel>
		        <title>Retreat</title>
		        <link>https://updates.retreat.computer/appcast.xml</link>
		        <description>Updates for Retreat.</description>
		        <language>en</language>
		    </channel>
		</rss>
	SKELETON
else
    fail "appcast returned HTTP $HTTP_CODE. Only a confirmed first publication may use --initialize after a 404."
fi

# The new item goes in ahead of </channel>. Sparkle picks the best version from
# the whole feed, so item order carries no meaning; the end keeps the merge to
# one anchor every well-formed feed has.
awk -v itemfile="$ITEM" -v feed="$FEED_URL" '
    /<item[ >]/ { seenItem=1 }
    !seenItem && /<link>.*<\/link>/ { sub(/<link>.*<\/link>/, "<link>" feed "</link>") }
	/<\/channel>/ {
		while ((getline line < itemfile) > 0) print "        " line
		close(itemfile)
	}
	{ print }
' "$CURRENT" >"$MERGED"

xmllint --nonet --noout "$MERGED" || fail "the merged appcast is not well-formed XML. Nothing was uploaded."
versions() {
    xmllint --nonet --xpath "/rss/channel/item/*[local-name()='version']/text()" "$1"
}
old_count="$(xmllint --xpath 'count(/rss/channel/item)' "$CURRENT")"
new_count="$(xmllint --xpath 'count(/rss/channel/item)' "$MERGED")"
[[ "$new_count" == "$((old_count + 1))" ]] || fail "unexpected number of merged entries."
if (( old_count > 0 )); then
    versions "$CURRENT" > "$WORK/expected"
else
    : > "$WORK/expected"
fi
printf '%s\n' "$NEW_BUILD" >> "$WORK/expected"
versions "$MERGED" > "$WORK/actual"
cmp -s "$WORK/expected" "$WORK/actual" || fail "build history changed during merge."

# ------------------------------------------------------------------ publish

echo
echo "Publishing Retreat $NEW_VERSION ($NEW_BUILD) to $FEED_URL"
echo "  download: $DOWNLOAD_URL"
echo "  bucket:   $BUCKET (account $ACCOUNT_ID)"
echo
if [[ "$ASSUME_YES" != "1" ]]; then
	printf 'Every installed Retreat will see this on its next check. Publish? [y/N] '
	read -r answer
	[[ "$answer" == "y" || "$answer" == "Y" ]] || {
		echo "Nothing was uploaded."
		exit 1
	}
fi

# A second publisher may have shipped while this prompt was open.
CHECK_CODE="$(fetch_feed "$WORK/recheck.xml")" || fail "could not recheck the feed."
[[ "$CHECK_CODE" == "$HTTP_CODE" ]] || fail "feed status changed. Re-run publication."
if [[ "$HTTP_CODE" == 200 ]]; then
    cmp -s "$CURRENT" "$WORK/recheck.xml" || fail "another publisher updated the feed. Re-run publication."
fi

# The download first, the feed second: between the two uploads the world holds
# a feed that does not yet name this version and a download nothing points at,
# both harmless. The other order has a window where every installed Retreat
# can be offered a download that is not there yet.
if [[ -n "$DOWNLOAD_FILE" ]]; then
	CLOUDFLARE_ACCOUNT_ID="$ACCOUNT_ID" wrangler r2 object put \
		"$BUCKET/$(basename "$DOWNLOAD_FILE")" \
		--file "$DOWNLOAD_FILE" --content-type "application/octet-stream" --remote
	curl -fsSL -o /dev/null "$DOWNLOAD_URL" ||
		fail "the disk image was uploaded but $DOWNLOAD_URL does not answer.
       The feed was NOT published. Look at the bucket before retrying."
	# The stable alias the marketing site links (site/src/pages/index.astro):
	# always the latest published release, so shipping never needs a site
	# edit. The feed's own enclosure keeps the versioned name — an appcast
	# item must point at bytes that never change under it.
	CLOUDFLARE_ACCOUNT_ID="$ACCOUNT_ID" wrangler r2 object put "$BUCKET/Retreat.dmg" \
		--file "$DOWNLOAD_FILE" --content-type "application/octet-stream" --remote
	echo "  updated the Retreat.dmg alias"
fi

CLOUDFLARE_ACCOUNT_ID="$ACCOUNT_ID" wrangler r2 object put "$BUCKET/appcast.xml" \
	--file "$MERGED" --content-type "application/xml" --remote

# Read back what the world now sees. The custom domain does not cache the
# object (cf-cache-status: DYNAMIC), so this answers immediately.
VERIFY="$WORK/verify.xml"
curl -fsS "$FEED_URL" -o "$VERIFY" || fail "the feed did not answer after upload."
cmp -s "$MERGED" "$VERIFY" ||
	fail "the hosted feed does not match what was uploaded. Look before retrying."

echo
echo "Published. $FEED_URL now offers Retreat $NEW_VERSION ($NEW_BUILD)."
