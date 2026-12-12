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
#     Signing/Retreat_Daemon_Developer_ID.provisionprofile
#     All three are gitignored. Re-download them from the developer portal.
#   * A notarytool keychain profile (default name: retreat-notary), stored with
#         xcrun notarytool store-credentials retreat-notary \
#             --apple-id <id> --team-id TJ3XUYKKCF --password <app-specific>
#
# Environment overrides:
#   RETREAT_SIGNING_IDENTITY          full identity string, if you have several
#   RETREAT_NOTARY_PROFILE            notarytool keychain profile name
#   RETREAT_DAEMON_NETWORK_EXTENSION  1 (default) or 0. 1 signs the wrapped
#                                     daemon with the restricted Network
#                                     Extension entitlement, authorized by the
#                                     profile embedded in the wrapper (issue #82).
#                                     0 signs it with
#                                     RetreatDaemon-NoNetworkExtension.entitlements,
#                                     which produces a daemon that runs but
#                                     cannot arm the filter (observed 2026-07-26,
#                                     issue #73) — the script warns loudly and it
#                                     must not ship.
#   RETREAT_SPARKLE_PUBLIC_KEY        EdDSA public key for SUPublicEDKey
#   RETREAT_SPARKLE_FEED_URL          appcast URL for SUFeedURL
#
# CI never runs this. CI builds with CODE_SIGNING_ALLOWED=NO and signs nothing.

# Every verification below reads a tool's output through a pipe, and `pipefail`
# on the next line makes that a trap: a consumer that stops reading early —
# `grep -q`, `head`, `grep -m1` — kills the producer with SIGPIPE, the pipeline's
# status becomes 141, and `||` reads that as "the check did not pass". It fired
# on a correct build (issue #86): the wrapper's `Identifier=` is line 2 of
# codesign's 14, so `grep -q` matched, exited, and the check failed *because* it
# matched. So every check here consumes all of its input — `grep … >/dev/null`
# rather than `grep -q`, `sed -n '1p'` rather than `head -1`. DistributionTests
# holds every script in Scripts/ to it.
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
DAEMON_BUNDLE_ID="com.redspring.Retreat.daemon"

# Where the daemon's app-like wrapper sits inside Retreat.app, and the launchd
# job's BundleProgram, which must agree with it (issue #82).
DAEMON_WRAPPER_PATH="Contents/Library/Helpers/RetreatDaemon.app"
DAEMON_EXECUTABLE_PATH="$DAEMON_WRAPPER_PATH/Contents/MacOS/RetreatDaemon"

# The wrapper's own copy of the system extension (issue #88). NEFilterManager
# resolves `providerBundleIdentifier` inside the *calling process's* bundle: it
# looks for Contents/Library/SystemExtensions there and computes the provider's
# designated requirement from what it finds. The daemon is the process that arms
# the filter (ADR 0013, ADR 0014), so the daemon's bundle is the one that has to
# answer, and before this the wrapper had no such directory —
# `nesessionmanager` refused every session with "Content filter provider is not
# installed" while the configuration read enabled. The copy inside Retreat.app
# stays exactly where it was: that is the one `sysextd` activates.
#
# Assembled by the RetreatDaemon target's "Embed System Extensions in the daemon
# wrapper" copy phase, so CI, the dev-daemon loop and this script all produce the
# same layout. This script only signs it and checks it arrived.
DAEMON_SYSTEM_EXTENSION_PATH="$DAEMON_WRAPPER_PATH/Contents/Library/SystemExtensions/$FILTER_BUNDLE_ID.systemextension"

APP_PROFILE="$ROOT/Signing/Retreat_App_Developer_ID.provisionprofile"
FILTER_PROFILE="$ROOT/Signing/Retreat_Filter_Developer_ID.provisionprofile"
DAEMON_PROFILE="$ROOT/Signing/Retreat_Daemon_Developer_ID.provisionprofile"

ENTITLEMENTS="$ROOT/Retreat/Entitlements/DeveloperID"
APP_ENTITLEMENTS="$ENTITLEMENTS/Retreat.entitlements"
FILTER_ENTITLEMENTS="$ENTITLEMENTS/RetreatFilter.entitlements"
# Defaults to 1 since issue #82: the daemon is now wrapped in an app-like bundle
# that embeds its own provisioning profile, so the restricted entitlement is
# authorized rather than unvouched-for. Issue #73's AMFI kill came from signing a
# bare Mach-O with it; there is no bare Mach-O to sign any more.
DAEMON_NETWORK_EXTENSION="${RETREAT_DAEMON_NETWORK_EXTENSION:-1}"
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
		sed -n '3,44p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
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
	# `sed -n '1s/…/p'` rather than `head -1`: sed reads to the end of its input,
	# so the greps ahead of it finish writing instead of dying of SIGPIPE (issue
	# #86). `|| true` is what lets the message below be reached at all — with no
	# matching identity the greps exit 1, and under `set -e` a failed command
	# substitution ends the script without saying what was missing.
	IDENTITY="$(security find-identity -v -p codesigning |
		grep "Developer ID Application" | grep "$TEAM_ID" |
		sed -E -n '1s/.*"(.*)"$/\1/p' || true)"
fi
if [[ -z "${IDENTITY:-}" ]]; then
	note_missing "a \"Developer ID Application: … ($TEAM_ID)\" signing identity in the keychain.
           Download it from the developer portal, or set RETREAT_SIGNING_IDENTITY."
else
	echo "  identity: $IDENTITY"
fi

for profile in "$APP_PROFILE" "$FILTER_PROFILE" "$DAEMON_PROFILE"; do
	if [[ ! -f "$profile" ]]; then
		note_missing "$profile
           Re-download the Developer ID provisioning profile from the developer
           portal (the file is gitignored on purpose) and save it there."
	fi
done

# The daemon profile is the newest of the three and may not exist in the portal
# at all yet, so the generic "re-download it" line above would send someone
# looking for something that was never minted. Issue #82's human prerequisite.
if [[ ! -f "$DAEMON_PROFILE" ]]; then
	cat >&2 <<-NOTE

		  The daemon profile needs an App ID for $DAEMON_BUNDLE_ID with the
		  Network Extensions capability, and a Developer ID provisioning profile
		  minted for it. It is what authorizes the restricted
		  content-filter-provider-systemextension entitlement on the wrapped
		  daemon; without it nothing vouches for that entitlement and AMFI kills
		  the daemon at exec (issue #73). Creating it is the human prerequisite
		  issue #82 names, and this script builds nothing until it exists.

	NOTE
fi

# Checked again after the archive (where the value is written into the built
# Info.plist); named here so a shell without it fails before the archive is
# spent rather than after.
if [[ -z "${RETREAT_SPARKLE_PUBLIC_KEY:-}" ]]; then
	note_missing "RETREAT_SPARKLE_PUBLIC_KEY in the environment.
           Sparkle verifies every downloaded update against it (SUPublicEDKey);
           read it from the release Mac's keychain with generate_keys -p.
           See Scripts/sparkle-keys.sh."
fi

if [[ "$SKIP_NOTARIZE" == "0" ]]; then
	if ! notary_error="$(xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" 2>&1 >/dev/null)"; then
		if [[ "$notary_error" == *"required agreement"* ]]; then
			note_missing "an active Apple Developer agreement. Ask the Account Holder to review
           pending agreements at https://developer.apple.com/account/ and retry."
		else
			note_missing "notary service access for keychain profile \"$NOTARY_PROFILE\".
           Run xcrun notarytool history --keychain-profile $NOTARY_PROFILE for details.
           If the profile is missing, store it once with:
             xcrun notarytool store-credentials $NOTARY_PROFILE \\
                 --apple-id <apple-id> --team-id $TEAM_ID --password <app-specific-password>
           Use --skip-notarize only for a packaging dry run."
		fi
	fi
fi

echo "  daemon entitlements: $(basename "$DAEMON_ENTITLEMENTS")"

if [[ "$DAEMON_NETWORK_EXTENSION" != "1" ]]; then
	cat >&2 <<-'WARNING'

		  ******************************* WARNING *******************************
		  RETREAT_DAEMON_NETWORK_EXTENSION=0 signs the daemon with no Network
		  Extension entitlement at all.

		  Observed 2026-07-26 on macOS 15.7 (issue #73): that daemon runs and
		  answers XPC, and it cannot arm the filter — `--report-status` reported
		  filterIsArmed: false, and NEFilterManager.removeFromPreferences()
		  refused the uninstall path with permission denied. It enforces nothing.

		  Since issue #82 the daemon is wrapped in an app-like bundle that embeds
		  its own provisioning profile, which is what authorizes the restricted
		  entitlement, so this value no longer has a reason to be chosen. It stays
		  reachable to reproduce the observation, not to ship. See
		  docs/distribution.md "The daemon's restricted entitlement".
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

# `sed -n '1p'`, not `head -1`, for the reason given beside `set -o pipefail`:
# head stops reading at the first line and find dies of SIGPIPE (issue #86).
SYSTEM_EXTENSION="$(find "$APP/Contents/Library/SystemExtensions" -maxdepth 1 -name '*.systemextension' | sed -n '1p')"
[[ -n "$SYSTEM_EXTENSION" ]] || fail "no system extension inside the archived app — the Embed System Extensions phase did not run."
DAEMON_WRAPPER="$APP/$DAEMON_WRAPPER_PATH"
DAEMON="$APP/$DAEMON_EXECUTABLE_PATH"
[[ -d "$DAEMON_WRAPPER" ]] || fail "no daemon wrapper at $DAEMON_WRAPPER_PATH inside the archived app.
       The daemon ships wrapped in an app-like bundle so it can embed a
       provisioning profile (issue #82). Check the RetreatDaemon target's product
       type and the Embed Daemon copy phase in Retreat.xcodeproj."
[[ -x "$DAEMON" ]] || fail "no RetreatDaemon executable inside $DAEMON_WRAPPER_PATH."

DAEMON_SYSTEM_EXTENSION="$APP/$DAEMON_SYSTEM_EXTENSION_PATH"
[[ -d "$DAEMON_SYSTEM_EXTENSION" ]] || fail "no system extension inside the daemon's wrapper at
       $DAEMON_SYSTEM_EXTENSION_PATH.
       NEFilterManager resolves the provider inside the calling process's own
       bundle, so the daemon's wrapper needs its own copy or every session is
       refused with \"Content filter provider is not installed\" (issue #88).
       Check the RetreatDaemon target's \"Embed System Extensions in the daemon
       wrapper\" copy phase in Retreat.xcodeproj."

# The launchd job reaches the daemon through the wrapper, and the two paths are
# stated in two files. A disagreement is a daemon that never launches, so it is
# checked here rather than discovered on the walkthrough Mac.
LAUNCHD_PLIST="$APP/Contents/Library/LaunchDaemons/$DAEMON_BUNDLE_ID.plist"
BUNDLE_PROGRAM="$(/usr/libexec/PlistBuddy -c "Print :BundleProgram" "$LAUNCHD_PLIST" 2>/dev/null || true)"
[[ "$BUNDLE_PROGRAM" == "$DAEMON_EXECUTABLE_PATH" ]] ||
	fail "the launchd job's BundleProgram is \"$BUNDLE_PROGRAM\", not \"$DAEMON_EXECUTABLE_PATH\".
       SMAppService resolves it relative to the app bundle, so it must name the
       executable inside the daemon's wrapper (issue #82)."

# The floor the archive actually claims, not the setting behind it. Issue #67:
# every configuration carried Xcode's default 15.7 while ADR 0009, the README and
# RetreatCore/Package.swift all promised macOS 15, and the first external install
# — a Mac on macOS 15.1 — refused the app as "not compatible with this Mac."
# Launch Services reads LSMinimumSystemVersion, so that is what this reads.
say "Verifying the macOS floor"
for bundle in "$APP" "$SYSTEM_EXTENSION" "$DAEMON_WRAPPER"; do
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
# The whole point of the wrapper: a bundle can carry a profile, and the profile
# is what authorizes the daemon's restricted Network Extension entitlement.
# Apple's documented structure puts it beside Contents/Info.plist — see
# "Signing a daemon with a restricted entitlement" and issue #82.
cp "$DAEMON_PROFILE" "$DAEMON_WRAPPER/Contents/embedded.provisionprofile"
# The wrapper's copy of the extension gets the same profile as the app's copy:
# the two are the one product the RetreatFilter target built, and they are given
# the same profile, entitlements and identity so the designated requirement
# NEFilterManager computes from either is the one `sysextd` computes from the
# copy it activated (issue #88).
cp "$FILTER_PROFILE" "$DAEMON_SYSTEM_EXTENSION/Contents/embedded.provisionprofile"
echo "  app:            $(basename "$APP_PROFILE")"
echo "  filter:         $(basename "$FILTER_PROFILE")"
echo "  filter (again): $(basename "$FILTER_PROFILE") → $DAEMON_SYSTEM_EXTENSION_PATH/Contents/"
echo "  daemon:         $(basename "$DAEMON_PROFILE") → $DAEMON_WRAPPER_PATH/Contents/"

# Sparkle is linked (SparkleUpdater), so a release without the public key is a
# release no installed Retreat could ever verify an update from — every check
# would find the update and refuse the download. The feed URL itself is not
# written here: SparkleUpdater answers it from UpdaterConfiguration.feedURL
# through the feedURLString(for:) delegate, so the URL is stated once, in code,
# where UpdaterConfigurationTests holds it. RETREAT_SPARKLE_FEED_URL remains as
# an override seam for testing against a staging feed.
SPARKLE_FRAMEWORK="$APP/Contents/Frameworks/Sparkle.framework"
[[ -d "$SPARKLE_FRAMEWORK" ]] || fail "no Sparkle.framework inside the archived app.
       The app links Sparkle via SPM (SparkleUpdater); an archive without the
       framework did not build the shipping composition. Check the Retreat
       target's package dependencies in Retreat.xcodeproj."
if [[ -z "${RETREAT_SPARKLE_PUBLIC_KEY:-}" ]]; then
	fail "RETREAT_SPARKLE_PUBLIC_KEY is not set.
       Sparkle verifies every downloaded update against this EdDSA public key
       (SUPublicEDKey); a build shipped without it can never update itself.
       Read it from the release Mac's keychain with:
           \"\$SPARKLE_BIN/generate_keys\" -p
       See Scripts/sparkle-keys.sh and docs/distribution.md § Key custody."
fi
[[ "$(plutil -extract SUAllowsAutomaticUpdates raw "$APP/Contents/Info.plist")" == false ]] ||
    fail "This archive does not disable automatic installation. Check Retreat-Info.plist."
say "Writing Sparkle keys into Info.plist"
/usr/libexec/PlistBuddy \
	-c "Add :SUPublicEDKey string $RETREAT_SPARKLE_PUBLIC_KEY" \
	-c "Add :SUEnableSystemProfiling bool false" \
	"$APP/Contents/Info.plist"
if [[ -n "${RETREAT_SPARKLE_FEED_URL:-}" ]]; then
	/usr/libexec/PlistBuddy \
		-c "Add :SUFeedURL string $RETREAT_SPARKLE_FEED_URL" \
		"$APP/Contents/Info.plist"
	echo "  SUFeedURL override: $RETREAT_SPARKLE_FEED_URL (a testing seam — the shipping"
	echo "  feed is UpdaterConfiguration.feedURL, answered from code)"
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

# Sparkle ships executables of its own inside the framework — the two XPC
# services, the Autoupdate tool and Updater.app — and inside-out applies to
# them the same way it applies to the daemon's wrapper: nested code first,
# because signing a bundle seals what is inside it, and a framework re-signed
# over stale nested signatures is exactly the "verification failure you can
# disprove by hand" shape notarization rejects. `--preserve-metadata=entitlements`
# keeps the entitlements Sparkle's own build gave each piece (the Downloader
# XPC service is sandboxed by Sparkle on purpose); everything is re-signed with
# Retreat's identity and the hardened runtime, which notarization requires of
# every executable in the bundle. The order and flags are Sparkle's documented
# ones (sparkle-project.org/documentation/sandboxing/ § Code Signing).
sign_sparkle_nested() {
	local target="$1"
	codesign --force --timestamp --options runtime \
		--preserve-metadata=entitlements --sign "$IDENTITY" "$target"
	echo "  signed $(basename "$target")"
}

if [[ -d "$SPARKLE_FRAMEWORK" ]]; then
	while IFS= read -r -d '' service; do
		sign_sparkle_nested "$service"
	done < <(find "$SPARKLE_FRAMEWORK" -name '*.xpc' -type d -print0)
	# One grouped expression: without the outer parentheses, -print0 binds
	# only to the second alternative and Autoupdate is silently never signed.
	# The 2026-07-29 notarization (submission 8c1dca34) rejected exactly that:
	# "The binary is not signed with a valid Developer ID certificate", both
	# architectures, Autoupdate alone. The verification section reads the team
	# back off every one of these files so the mistake cannot ship again.
	while IFS= read -r -d '' nested; do
		sign_sparkle_nested "$nested"
	done < <(find "$SPARKLE_FRAMEWORK" \( \( -name 'Autoupdate' -type f \) -o \( -name 'Updater.app' -type d \) \) -print0)
fi

# Anything vendored in Frameworks (Sparkle itself, now that its nested code is
# sealed) is signed before the app that contains it.
if [[ -d "$APP/Contents/Frameworks" ]]; then
	while IFS= read -r -d '' framework; do
		codesign --force --timestamp --options runtime --sign "$IDENTITY" "$framework"
		echo "  signed $(basename "$framework")"
	done < <(find "$APP/Contents/Frameworks" -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) -print0)
fi

# Inside-out reaches two levels deep since issue #88: the extension inside the
# daemon's wrapper is signed first, then the wrapper that seals it, then the
# app's own copy of the extension, then the app that seals both. Signing the
# wrapper before the extension inside it would leave the wrapper sealing a
# bundle it no longer matches.
sign "$DAEMON_SYSTEM_EXTENSION" "$FILTER_ENTITLEMENTS"
# The wrapper, not the executable inside it: signing a bundle seals its contents
# and stamps the entitlements onto its main executable, and it is the bundle that
# holds the embedded profile authorizing them.
sign "$DAEMON_WRAPPER" "$DAEMON_ENTITLEMENTS" "$DAEMON_BUNDLE_ID"
sign "$SYSTEM_EXTENSION" "$FILTER_ENTITLEMENTS"
sign "$APP" "$APP_ENTITLEMENTS"

say "Verifying the signature"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign --display --entitlements :- "$APP" 2>/dev/null |
	grep 'system-extension.install' >/dev/null ||
	fail "the signed app is missing com.apple.developer.system-extension.install."
# The container app needs the Network Extension entitlement too, not just the
# extension: without it sysextd refuses every activation by policy and logs a
# misleading complaint about /Applications. Issue #60, Apple DTS thread 737894.
codesign --display --entitlements :- "$APP" 2>/dev/null |
	grep 'content-filter-provider-systemextension' >/dev/null ||
	fail "the signed app is missing the -systemextension entitlement value. The
       container app of a Network Extension system extension must carry it or no
       activation can ever succeed — see issue #60 and
       Entitlements/DeveloperID/Retreat.entitlements."
codesign --display --entitlements :- "$SYSTEM_EXTENSION" 2>/dev/null |
	grep 'content-filter-provider-systemextension' >/dev/null ||
	fail "the signed system extension is missing the -systemextension entitlement value."
# The wrapper's copy is what NEFilterManager reads to compute the provider's
# designated requirement (issue #88). A copy signed differently from the one
# sysextd activated would compute a different requirement, which is the same
# refusal by another route.
codesign --display --entitlements :- "$DAEMON_SYSTEM_EXTENSION" 2>/dev/null |
	grep 'content-filter-provider-systemextension' >/dev/null ||
	fail "the extension inside the daemon's wrapper is missing the -systemextension entitlement value.
       It has to be the same bundle, signed the same way, as the copy at
       Contents/Library/SystemExtensions — see issue #88."
codesign --display --verbose=2 "$DAEMON_SYSTEM_EXTENSION" 2>&1 |
	grep "^Identifier=$FILTER_BUNDLE_ID\$" >/dev/null ||
	fail "the extension inside the daemon's wrapper does not identify itself as $FILTER_BUNDLE_ID.
       NEFilterManager matches the configuration's providerBundleIdentifier
       against what it finds in the calling process's bundle (issue #88)."
# Read off the *executable inside the wrapper*, which is the code AMFI checks and
# the code NEFilterManager asks about. Reading the wrapper directory would answer
# the same question by inference; this answers it about the file that runs.
if [[ "$DAEMON_NETWORK_EXTENSION" == "1" ]]; then
	codesign --display --entitlements :- "$DAEMON" 2>/dev/null |
		grep 'content-filter-provider-systemextension' >/dev/null ||
		fail "the wrapped daemon executable is missing the -systemextension entitlement value.
       The daemon arms and disarms the content filter through NEFilterManager
       (ADR 0014), and a root process without this entitlement cannot: observed
       2026-07-26, filterIsArmed: false and a permission-denied from
       removeFromPreferences() (issue #73). The wrapper at $DAEMON_WRAPPER_PATH
       and the profile inside it exist to make the entitlement legitimate —
       issue #82. Check Signing/Retreat_Daemon_Developer_ID.provisionprofile
       really authorizes it, and that RETREAT_DAEMON_NETWORK_EXTENSION is 1."
	echo "  entitlements present on the app, both copies of the extension and the wrapped daemon."
else
	echo "  entitlements present on the app and both copies of the extension."
	echo "  (the daemon was signed without the Network Extension entitlement — it cannot arm the filter)"
fi
codesign --display --verbose=2 "$DAEMON_WRAPPER" 2>&1 |
	grep "^Identifier=$DAEMON_BUNDLE_ID\$" >/dev/null ||
	fail "the signed daemon wrapper does not identify itself as $DAEMON_BUNDLE_ID.
       The embedded profile is minted for that App ID and authorizes nothing else."
# Every executable Sparkle ships must carry Retreat's team, read back off the
# files themselves: notarization refuses any executable in the bundle signed
# with anything less than a Developer ID, and a nested file the signing loop
# quietly skipped looks exactly like a signed build until Apple says otherwise
# (observed 2026-07-29, submission 8c1dca34 — Autoupdate, see the signing loop).
for nested in Autoupdate Updater.app XPCServices/Downloader.xpc XPCServices/Installer.xpc; do
	codesign --display --verbose=4 "$SPARKLE_FRAMEWORK/Versions/Current/$nested" 2>&1 |
		grep "^TeamIdentifier=$TEAM_ID\$" >/dev/null ||
		fail "Sparkle's $nested is not signed with Retreat's Developer ID (team $TEAM_ID).
       Notarization will refuse the whole disk image over this one file. Check
       the Sparkle nested-code signing loop above — and that Sparkle's layout
       still puts $nested where this check looks."
	echo "  Sparkle $nested: TeamIdentifier $TEAM_ID"
done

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
	echo "  This signed disk image is NOT notarized. macOS can reject the website"
	echo "  filter even on the build Mac. Do not ship it or use it to test setup."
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
trap 'rmdir "$CHECK_MOUNT" 2>/dev/null || true' EXIT
hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$CHECK_MOUNT" >/dev/null
trap 'hdiutil detach "$CHECK_MOUNT" >/dev/null && rmdir "$CHECK_MOUNT"' EXIT
spctl -a -vv "$CHECK_MOUNT/Retreat.app"
codesign --verify --deep --strict --verbose=2 "$CHECK_MOUNT/Retreat.app"
hdiutil detach "$CHECK_MOUNT" >/dev/null
trap - EXIT
rmdir "$CHECK_MOUNT" 2>/dev/null || true

say "Appcast entry"
"$ROOT/Scripts/appcast-entry.sh" "$DMG" "$VERSION" "$BUILD_NUMBER" || true

say "Done"
echo "  $DMG"
echo "  Paste the output above into issue #32 — it is the acceptance record."
