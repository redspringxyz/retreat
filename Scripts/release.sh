#!/usr/bin/env bash
#
# Builds the official Retreat release: archive, re-sign inside-out with
# Developer ID, notarize, staple, and package a DMG (ADR 0008, ticket 0016).
#
#   ./Scripts/release.sh                 # the whole pipeline
#   ./Scripts/release.sh --skip-notarize # signing only, for a dry run
#   ./Scripts/release.sh --check         # preflight only: say what is missing
#
# Why not Xcode's Organizer: with Xcode 26 and earlier the Direct Distribution
# flow cannot export an app containing a Network Extension system extension.
# Apple's documented workaround — and this script — is to archive, swap in the
# Developer ID provisioning profiles and the `-systemextension`-suffixed
# entitlements, and re-sign every nested component from the inside out.
# See docs/distribution.md and Apple DTS forum thread 737894.
#
# What it needs, and refuses to guess at:
#
#   * A "Developer ID Application: … (TJ3XUYKKCF)" identity in the keychain.
#   * Signing/Retreat_App_Developer_ID.provisionprofile
#     Signing/Retreat_Filter_Developer_ID.provisionprofile
#     Both are gitignored. Re-download them from the developer portal.
#   * A notarytool keychain profile (default name: retreat-notary), stored with
#         xcrun notarytool store-credentials retreat-notary \
#             --apple-id <id> --team-id TJ3XUYKKCF --password <app-specific>
#
# Environment overrides:
#   RETREAT_SIGNING_IDENTITY          full identity string, if you have several
#   RETREAT_NOTARY_PROFILE            notarytool keychain profile name
#   RETREAT_DAEMON_NETWORK_EXTENSION  0 (default) or 1. 0 signs the daemon with
#                                     RetreatDaemon-NoNetworkExtension.entitlements.
#                                     1 signs it with the restricted Network
#                                     Extension entitlement, which on macOS 15.7
#                                     produced a daemon AMFI kills at exec
#                                     (observed 2026-07-26, issue #73) — the
#                                     script warns loudly and it must not ship.
#   RETREAT_SPARKLE_PUBLIC_KEY        EdDSA public key for SUPublicEDKey
#   RETREAT_SPARKLE_FEED_URL          appcast URL for SUFeedURL
#
# CI never runs this. CI builds with CODE_SIGNING_ALLOWED=NO and signs nothing.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$ROOT/Retreat/Retreat.xcodeproj"
BUILD="$ROOT/.build/release"
ARCHIVE="$BUILD/Retreat.xcarchive"
STAGE="$BUILD/stage"
# Issue #71: without this, xcodebuild archives into the shared
# ~/Library/Developer/Xcode/DerivedData, where the intermediate Retreat.app gets
# registered with LaunchServices and outlives the release. Kept inside the
# script's own working area so the cleanup below can take it with the rest.
DERIVED_DATA="$BUILD/DerivedData"
DIST="$ROOT/dist"

TEAM_ID="TJ3XUYKKCF"
APP_BUNDLE_ID="com.redspring.Retreat"
FILTER_BUNDLE_ID="com.redspring.Retreat.filter"

APP_PROFILE="$ROOT/Signing/Retreat_App_Developer_ID.provisionprofile"
FILTER_PROFILE="$ROOT/Signing/Retreat_Filter_Developer_ID.provisionprofile"

ENTITLEMENTS="$ROOT/Retreat/Entitlements/DeveloperID"
APP_ENTITLEMENTS="$ENTITLEMENTS/Retreat.entitlements"
FILTER_ENTITLEMENTS="$ENTITLEMENTS/RetreatFilter.entitlements"
# Defaults to 0 since issue #73: signing the bare-Mach-O daemon with the
# restricted Network Extension entitlement produced a daemon AMFI kills at exec
# on macOS 15.7 (observed 2026-07-26). The warning below says the rest.
DAEMON_NETWORK_EXTENSION="${RETREAT_DAEMON_NETWORK_EXTENSION:-0}"
if [[ "$DAEMON_NETWORK_EXTENSION" == "1" ]]; then
	DAEMON_ENTITLEMENTS="$ENTITLEMENTS/RetreatDaemon.entitlements"
else
	DAEMON_ENTITLEMENTS="$ENTITLEMENTS/RetreatDaemon-NoNetworkExtension.entitlements"
fi

NOTARY_PROFILE="${RETREAT_NOTARY_PROFILE:-retreat-notary}"

SKIP_NOTARIZE=0
CHECK_ONLY=0
for argument in "$@"; do
	case "$argument" in
	--skip-notarize) SKIP_NOTARIZE=1 ;;
	--check) CHECK_ONLY=1 ;;
	-h | --help)
		sed -n '3,40p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
		exit 64
		;;
	*)
		echo "error: unknown argument $argument" >&2
		exit 64
		;;
	esac
done

say() { printf '\n\033[1m==> %s\033[0m\n' "$1"; }
fail() {
	echo "error: $1" >&2
	exit 1
}

# ---------------------------------------------------------------- preflight

missing=0
note_missing() {
	echo "  missing: $1" >&2
	missing=1
}

say "Preflight"

if [[ -n "${RETREAT_SIGNING_IDENTITY:-}" ]]; then
	IDENTITY="$RETREAT_SIGNING_IDENTITY"
else
	IDENTITY="$(security find-identity -v -p codesigning |
		grep "Developer ID Application" | grep "$TEAM_ID" |
		head -1 | sed -E 's/.*"(.*)"$/\1/')"
fi
if [[ -z "${IDENTITY:-}" ]]; then
	note_missing "a \"Developer ID Application: … ($TEAM_ID)\" signing identity in the keychain.
           Download it from the developer portal, or set RETREAT_SIGNING_IDENTITY."
else
	echo "  identity: $IDENTITY"
fi

for profile in "$APP_PROFILE" "$FILTER_PROFILE"; do
	if [[ ! -f "$profile" ]]; then
		note_missing "$profile
           Re-download the Developer ID provisioning profile from the developer
           portal (the file is gitignored on purpose) and save it there."
	fi
done

if [[ "$SKIP_NOTARIZE" == "0" ]]; then
	if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
		note_missing "notarytool credentials for keychain profile \"$NOTARY_PROFILE\".
           Store them once with:
             xcrun notarytool store-credentials $NOTARY_PROFILE \\
                 --apple-id <apple-id> --team-id $TEAM_ID --password <app-specific-password>
           Or re-run with --skip-notarize to sign without notarizing."
	fi
fi

echo "  daemon entitlements: $(basename "$DAEMON_ENTITLEMENTS")"

if [[ "$DAEMON_NETWORK_EXTENSION" == "1" ]]; then
	cat >&2 <<-'WARNING'

		  ******************************* WARNING *******************************
		  RETREAT_DAEMON_NETWORK_EXTENSION=1 signs RetreatDaemon with the
		  restricted content-filter-provider-systemextension entitlement.

		  Observed 2026-07-26 on macOS 15.7: the resulting daemon is killed by
		  AMFI at exec. Direct execution exits 137 (SIGKILL); under launchd it
		  became a spawn loop at the 10-second throttle (launchctl print: runs =
		  822, last exit code = 78: EX_CONFIG), and onboarding's enforcement test
		  hung forever on the XPC call queued against it. A bare Mach-O cannot
		  embed a provisioning profile, so nothing authorizes the entitlement.

		  This value stays reachable only for a future daemon shape that can
		  carry a profile. Do not ship a build made with it. See
		  docs/distribution.md "The daemon's restricted entitlement" and issue #73.
		  ***********************************************************************

	WARNING
fi

if [[ "$missing" == "1" ]]; then
	fail "the release pipeline cannot run until the items above exist. Nothing was built."
fi
echo "  preflight passed."
[[ "$CHECK_ONLY" == "1" ]] && exit 0

# ------------------------------------------------------------------ archive

say "Archiving"
rm -rf "$ARCHIVE" "$STAGE"
mkdir -p "$BUILD"

# Signed from scratch below, so the archive itself is left unsigned: an
# automatic-signing archive would need the Developer ID profiles installed in
# Xcode's own store and would still produce a signature this script replaces.
xcodebuild \
	-project "$PROJECT" \
	-scheme Retreat \
	-configuration Release \
	-destination 'generic/platform=macOS' \
	-archivePath "$ARCHIVE" \
	-derivedDataPath "$DERIVED_DATA" \
	CODE_SIGNING_ALLOWED=NO \
	CODE_SIGN_IDENTITY="" \
	archive

APP="$STAGE/Retreat.app"
mkdir -p "$STAGE"
cp -R "$ARCHIVE/Products/Applications/Retreat.app" "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")"
BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist")"
echo "  Retreat $VERSION ($BUILD_NUMBER)"

SYSTEM_EXTENSION="$(find "$APP/Contents/Library/SystemExtensions" -maxdepth 1 -name '*.systemextension' | head -1)"
[[ -n "$SYSTEM_EXTENSION" ]] || fail "no system extension inside the archived app — the Embed System Extensions phase did not run."
DAEMON="$APP/Contents/MacOS/RetreatDaemon"
[[ -x "$DAEMON" ]] || fail "no RetreatDaemon inside the archived app."

# The floor the archive actually claims, not the setting behind it. Issue #67:
# every configuration carried Xcode's default 15.7 while ADR 0009, the README and
# RetreatCore/Package.swift all promised macOS 15, and the first external install
# — a Mac on macOS 15.1 — refused the app as "not compatible with this Mac."
# Launch Services reads LSMinimumSystemVersion, so that is what this reads.
say "Verifying the macOS floor"
for bundle in "$APP" "$SYSTEM_EXTENSION"; do
	floor="$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" \
		"$bundle/Contents/Info.plist" 2>/dev/null || true)"
	[[ "$floor" == "15.0" ]] ||
		fail "$(basename "$bundle") declares LSMinimumSystemVersion \"$floor\", not 15.0.
       ADR 0009 promises macOS 15 or later; a higher floor refuses the install on
       every Mac below it. Correct MACOSX_DEPLOYMENT_TARGET in
       Retreat/Retreat.xcodeproj — see issue #67 — rather than this check."
	echo "  $(basename "$bundle"): LSMinimumSystemVersion $floor"
done

# ------------------------------------------------- provisioning + Info.plist

say "Embedding provisioning profiles"
cp "$APP_PROFILE" "$APP/Contents/embedded.provisionprofile"
cp "$FILTER_PROFILE" "$SYSTEM_EXTENSION/Contents/embedded.provisionprofile"
echo "  app:    $(basename "$APP_PROFILE")"
echo "  filter: $(basename "$FILTER_PROFILE")"
# The daemon is a bare Mach-O and cannot carry one, which is why it is signed
# without the restricted Network Extension entitlement by default (issue #73);
# see docs/distribution.md.

if [[ -n "${RETREAT_SPARKLE_PUBLIC_KEY:-}" ]]; then
	say "Writing Sparkle keys into Info.plist"
	/usr/libexec/PlistBuddy \
		-c "Add :SUPublicEDKey string $RETREAT_SPARKLE_PUBLIC_KEY" \
		-c "Add :SUEnableSystemProfiling bool false" \
		"$APP/Contents/Info.plist"
	if [[ -n "${RETREAT_SPARKLE_FEED_URL:-}" ]]; then
		/usr/libexec/PlistBuddy \
			-c "Add :SUFeedURL string $RETREAT_SPARKLE_FEED_URL" \
			"$APP/Contents/Info.plist"
	fi
else
	echo "  (no RETREAT_SPARKLE_PUBLIC_KEY — Sparkle is not linked yet; see docs/design/updates.md)"
fi

# --------------------------------------------------------------- signing

# Inside-out: nested code first, the enclosing bundle last, because signing a
# bundle seals what is inside it. Re-signing a component after its container
# invalidates the container's signature.
sign() {
	local target="$1" entitlements="$2" identifier="${3:-}"
	local arguments=(
		--force
		--timestamp
		--options runtime
		--sign "$IDENTITY"
		--entitlements "$entitlements"
	)
	[[ -n "$identifier" ]] && arguments+=(--identifier "$identifier")
	codesign "${arguments[@]}" "$target"
	echo "  signed $(basename "$target")"
}

say "Signing inside-out"

# Anything vendored later (Sparkle, for one) lands here and must be signed
# before the app that contains it.
if [[ -d "$APP/Contents/Frameworks" ]]; then
	while IFS= read -r -d '' framework; do
		codesign --force --timestamp --options runtime --sign "$IDENTITY" "$framework"
		echo "  signed $(basename "$framework")"
	done < <(find "$APP/Contents/Frameworks" -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) -print0)
fi

sign "$DAEMON" "$DAEMON_ENTITLEMENTS" "com.redspring.Retreat.daemon"
sign "$SYSTEM_EXTENSION" "$FILTER_ENTITLEMENTS"
sign "$APP" "$APP_ENTITLEMENTS"

say "Verifying the signature"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign --display --entitlements :- "$APP" 2>/dev/null | grep -q 'system-extension.install' ||
	fail "the signed app is missing com.apple.developer.system-extension.install."
# The container app needs the Network Extension entitlement too, not just the
# extension: without it sysextd refuses every activation by policy and logs a
# misleading complaint about /Applications. Issue #60, Apple DTS thread 737894.
codesign --display --entitlements :- "$APP" 2>/dev/null |
	grep -q 'content-filter-provider-systemextension' ||
	fail "the signed app is missing the -systemextension entitlement value. The
       container app of a Network Extension system extension must carry it or no
       activation can ever succeed — see issue #60 and
       Entitlements/DeveloperID/Retreat.entitlements."
codesign --display --entitlements :- "$SYSTEM_EXTENSION" 2>/dev/null |
	grep -q 'content-filter-provider-systemextension' ||
	fail "the signed system extension is missing the -systemextension entitlement value."
echo "  entitlements present on the app and the extension."

# ------------------------------------------------------------------- DMG

say "Packaging the disk image"
mkdir -p "$DIST"
DMG="$DIST/Retreat-$VERSION.dmg"
DMG_ROOT="$BUILD/dmg"
rm -rf "$DMG_ROOT" "$DMG"
mkdir -p "$DMG_ROOT"
cp -R "$APP" "$DMG_ROOT/Retreat.app"
# The drag target. Retreat *must* live in /Applications: macOS refuses a system
# extension request from anywhere else (SystemExtensionActivator).
ln -s /Applications "$DMG_ROOT/Applications"
hdiutil create -volname "Retreat" -srcfolder "$DMG_ROOT" -ov -format UDZO "$DMG" >/dev/null
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
echo "  $DMG"

# The two staged copies and the archive's derived data existed only to build the
# image, and each one holds another Retreat.app for LaunchServices and sysextd to
# resolve against — real ambiguity about which copy macOS is talking about when
# an activation goes wrong (issues #60 and #71). The image is built and signed by
# the time this runs, and any failure above exits before it, so a build that
# needs debugging keeps all three. The .xcarchive stays on purpose: it carries
# the dSYMs. Delete it, and the other stale copies, with the recipe in
# docs/distribution.md.
rm -rf "$STAGE" "$DMG_ROOT" "$DERIVED_DATA"
echo "  removed the build's own copies ($STAGE, $DMG_ROOT, $DERIVED_DATA)"

# -------------------------------------------------------------- notarize

if [[ "$SKIP_NOTARIZE" == "1" ]]; then
	say "Skipping notarization (--skip-notarize)"
	echo "  The disk image is signed but NOT notarized. Gatekeeper will refuse it"
	echo "  on any Mac other than this one. Do not ship it."
	exit 0
fi

say "Notarizing"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait

say "Stapling"
xcrun stapler staple "$DMG"

say "Acceptance checks (ticket 0016's first criterion)"
echo "--- xcrun stapler validate"
xcrun stapler validate "$DMG"
echo "--- spctl -a -vvv -t install (disk image)"
spctl -a -vvv -t install "$DMG" || true
echo "--- spctl -a -vv (app inside the image)"
CHECK_MOUNT="$(mktemp -d)"
hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$CHECK_MOUNT" >/dev/null
spctl -a -vv "$CHECK_MOUNT/Retreat.app" || true
codesign --verify --deep --strict --verbose=2 "$CHECK_MOUNT/Retreat.app"
hdiutil detach "$CHECK_MOUNT" >/dev/null
rmdir "$CHECK_MOUNT" 2>/dev/null || true

say "Appcast entry"
"$ROOT/Scripts/appcast-entry.sh" "$DMG" "$VERSION" "$BUILD_NUMBER" || true

say "Done"
echo "  $DMG"
echo "  Paste the output above into issue #32 — it is the acceptance record."
