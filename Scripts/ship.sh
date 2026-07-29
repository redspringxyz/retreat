#!/usr/bin/env bash
#
# The whole release, one deliberate command: version bump, tests, the signed
# and notarized build (Scripts/release.sh), the GitHub release, and the
# appcast publish (Scripts/publish-appcast.sh).
#
# Versions are two-part, MAJOR.MINOR — 1.0, 1.1, 2.0 — because the build
# number (what Sparkle actually compares) carries the ordering and a third
# component was precision nothing here consumed.
#
#   ./Scripts/ship.sh minor          # 1.0 -> 1.1
#   ./Scripts/ship.sh major          # 1.1 -> 2.0
#   ./Scripts/ship.sh 1.2            # exactly this version
#   ./Scripts/ship.sh 1.2 --dry-run  # preflight + plan, mutate nothing
#
# Flags: --dry-run, --skip-tests, --yes (skip the one confirmation).
# Run with DEVELOPER_DIR=... if the release Xcode is not the default one; it
# is inherited by the tests and the archive alike.
#
# This script owns ordering and the version numbers, and nothing else: every
# check lives in the stage that owns it (release.sh refuses a missing key,
# publish-appcast.sh refuses an unsigned item), and ship.sh never
# re-implements a refusal — it only sequences the scripts that hold them.
#
# The ordering is the design. Everything that can fail cheaply fails first,
# and nothing public happens until the disk image is notarized and stapled:
#
#   preflight -> bump (local commit) -> tests -> release.sh
#     -> push + tag -> GitHub release -> appcast publish
#
# A failure before the push leaves the world unchanged outside this checkout
# — one local commit, resettable. From the push on, every step is
# individually idempotent, so recovery from any partial failure is running
# the same command again **with the explicit version** (`ship.sh 1.2`, not
# `ship.sh minor` — a bump argument on a resumed run would bump twice):
# a bump already committed is skipped, an existing notarized image is kept, an
# existing tag, release and published feed entry are each detected and
# skipped.
#
# Publishing an update is the act the key-custody notes treat as the
# sensitive one, so it stays behind a person: the one confirmation here, shown
# with the whole plan, is the deliberate step — everything after inherits it.

# The pipefail rule, same as release.sh: every check consumes all of its
# input; never `grep -q` or `head`. DistributionTests holds every script in
# Scripts/ to it (issue #86).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PBXPROJ="$ROOT/Retreat/Retreat.xcodeproj/project.pbxproj"
FEED_URL="https://updates.retreat.redspring.xyz/appcast.xml"

BUMP=""
DRY_RUN=0
SKIP_TESTS=0
ASSUME_YES=0
for argument in "$@"; do
	case "$argument" in
	minor | major) BUMP="$argument" ;;
	--dry-run) DRY_RUN=1 ;;
	--skip-tests) SKIP_TESTS=1 ;;
	--yes) ASSUME_YES=1 ;;
	-h | --help)
		sed -n '3,40p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
		exit 64
		;;
	*)
		if [[ "$argument" =~ ^[0-9]+\.[0-9]+$ ]]; then
			BUMP="$argument"
		else
			echo "error: unknown argument $argument (want minor|major|MAJOR.MINOR or a flag)" >&2
			exit 64
		fi
		;;
	esac
done
[[ -n "$BUMP" ]] || {
	echo "usage: ship.sh <minor|major|MAJOR.MINOR> [--dry-run] [--skip-tests] [--yes]" >&2
	exit 64
}

say() { printf '\n\033[1m==> %s\033[0m\n' "$1"; }
fail() {
	echo "error: $1" >&2
	exit 1
}

# ------------------------------------------------------------- the numbers

# Both numbers live in the pbxproj, once per build configuration, and every
# configuration must already agree — a disagreement means somebody edited one
# by hand, and guessing which value is "current" would ship the guess.
CURRENT_VERSION="$(sed -E -n 's/^[[:space:]]*MARKETING_VERSION = (.*);$/\1/p' "$PBXPROJ" | sort -u)"
CURRENT_BUILD="$(sed -E -n 's/^[[:space:]]*CURRENT_PROJECT_VERSION = (.*);$/\1/p' "$PBXPROJ" | sort -u)"
[[ "$(printf '%s\n' "$CURRENT_VERSION" | wc -l | tr -d ' ')" == "1" ]] ||
	fail "the targets disagree about MARKETING_VERSION ($(printf '%s ' $CURRENT_VERSION)). Fix the project before shipping."
[[ "$(printf '%s\n' "$CURRENT_BUILD" | wc -l | tr -d ' ')" == "1" ]] ||
	fail "the targets disagree about CURRENT_PROJECT_VERSION ($(printf '%s ' $CURRENT_BUILD)). Fix the project before shipping."

RESUME=0
case "$BUMP" in
minor | major)
	IFS=. read -r MAJOR MINOR <<<"$CURRENT_VERSION"
	MINOR="${MINOR:-0}"
	case "$BUMP" in
	minor) NEXT_VERSION="$MAJOR.$((MINOR + 1))" ;;
	major) NEXT_VERSION="$((MAJOR + 1)).0" ;;
	esac
	NEXT_BUILD="$((CURRENT_BUILD + 1))"
	;;
*)
	NEXT_VERSION="$BUMP"
	if [[ "$NEXT_VERSION" == "$CURRENT_VERSION" ]]; then
		# The project already carries this version: a resumed run. The build
		# number was bumped with it, so it stays.
		RESUME=1
		NEXT_BUILD="$CURRENT_BUILD"
	else
		NEXT_BUILD="$((CURRENT_BUILD + 1))"
	fi
	;;
esac

DMG="$ROOT/dist/Retreat-$NEXT_VERSION.dmg"
TAG="v$NEXT_VERSION"

# --------------------------------------------------------------- preflight

say "Preflight"

[[ -z "$(git -C "$ROOT" status --porcelain)" ]] ||
	fail "the working tree is not clean. Ship exactly what is committed, or stash what is not."
[[ "$(git -C "$ROOT" rev-parse --abbrev-ref HEAD)" == "main" ]] ||
	fail "releases ship from main."
git -C "$ROOT" fetch origin --tags --quiet
[[ "$(git -C "$ROOT" rev-list --count HEAD..origin/main)" == "0" ]] ||
	fail "main is behind origin/main. Pull (rebase) first."

if [[ "$RESUME" == "0" ]]; then
	[[ -z "$(git -C "$ROOT" tag --list "$TAG")" ]] ||
		fail "tag $TAG already exists locally but the project is at $CURRENT_VERSION.
       If this is a resume, re-run with the explicit version; otherwise the tag
       is stale and needs looking at before anything ships over it."
	[[ -z "$(git -C "$ROOT" ls-remote --tags origin "refs/tags/$TAG")" ]] ||
		fail "tag $TAG already exists on origin."
fi

command -v gh >/dev/null || fail "gh is not installed."
gh auth status >/dev/null 2>&1 || fail "gh is not logged in (gh auth login)."
command -v wrangler >/dev/null || fail "wrangler is not installed."
command -v xmllint >/dev/null || fail "xmllint is not available."
[[ -x "${SPARKLE_BIN:-}/sign_update" ]] ||
	fail "SPARKLE_BIN is not set to a directory containing sign_update.
       The appcast entry cannot be signed without it — see Scripts/sparkle-keys.sh."

# The build stages' own preflight: identity, the three profiles, the notary
# profile, the Sparkle public key. It prints what it checks.
"$ROOT/Scripts/release.sh" --check

# ------------------------------------------------------------------ the plan

say "The plan"
if [[ "$RESUME" == "1" ]]; then
	echo "  Resuming Retreat $NEXT_VERSION ($NEXT_BUILD) — already-done steps are skipped."
else
	echo "  Retreat $CURRENT_VERSION ($CURRENT_BUILD) -> $NEXT_VERSION ($NEXT_BUILD)"
fi
echo "  1. commit the version bump on main"
if [[ "$SKIP_TESTS" == "1" ]]; then
	echo "  2. tests: SKIPPED (--skip-tests)"
else
	echo "  2. the full test suite (app + RetreatCore packages)"
fi
echo "  3. Scripts/release.sh — archive, sign, notarize, staple, signed appcast entry"
echo "  4. push main and tag $TAG"
echo "  5. GitHub release $TAG with $(basename "$DMG")"
echo "  6. Scripts/publish-appcast.sh — $FEED_URL offers $NEXT_VERSION"

if [[ "$DRY_RUN" == "1" ]]; then
	say "Dry run"
	echo "  Preflight passed; nothing was changed."
	exit 0
fi

if [[ "$ASSUME_YES" != "1" ]]; then
	echo
	printf 'This ends with every installed Retreat offered %s. Ship it? [y/N] ' "$NEXT_VERSION"
	read -r answer
	[[ "$answer" == "y" || "$answer" == "Y" ]] || {
		echo "Nothing was changed."
		exit 1
	}
fi

# From here on, a failure should say how to pick the run back up.
resume_hint() {
	echo >&2
	echo "ship.sh stopped. Fix what it named, then resume with:" >&2
	echo "    ./Scripts/ship.sh $NEXT_VERSION" >&2
}
trap resume_hint ERR

# ------------------------------------------------------------ 1: the bump

if [[ "$RESUME" == "1" ]]; then
	say "Version bump (already committed — skipped)"
else
	say "Version bump"
	# Plain textual replacement, verified: every configuration held one value
	# (asserted above), so every configuration gets the new one, and the
	# counts prove nothing else moved.
	before="$(grep -c "MARKETING_VERSION = $CURRENT_VERSION;" "$PBXPROJ")"
	perl -pi -e "s/\QMARKETING_VERSION = $CURRENT_VERSION;\E/MARKETING_VERSION = $NEXT_VERSION;/g" "$PBXPROJ"
	perl -pi -e "s/\QCURRENT_PROJECT_VERSION = $CURRENT_BUILD;\E/CURRENT_PROJECT_VERSION = $NEXT_BUILD;/g" "$PBXPROJ"
	after="$(grep -c "MARKETING_VERSION = $NEXT_VERSION;" "$PBXPROJ")"
	[[ "$before" == "$after" && "$after" != "0" ]] ||
		fail "the version bump rewrote $after configuration(s) where $before held the old value. Look at $PBXPROJ before re-running."
	git -C "$ROOT" add "$PBXPROJ"
	git -C "$ROOT" commit --quiet -m "release: $NEXT_VERSION ($NEXT_BUILD)"
	echo "  committed: release: $NEXT_VERSION ($NEXT_BUILD)"
fi

# ---------------------------------------------------------------- 2: tests

if [[ "$SKIP_TESTS" == "1" ]]; then
	say "Tests (skipped)"
else
	say "Tests"
	xcodebuild -project "$ROOT/Retreat/Retreat.xcodeproj" -scheme Retreat \
		-destination 'platform=macOS' -skip-testing:RetreatUITests \
		CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" -quiet test
	(cd "$ROOT/RetreatCore" && swift test --quiet)
	echo "  green."
fi

# ---------------------------------------------------------------- 3: build

if [[ -f "$DMG" ]] && xcrun stapler validate "$DMG" >/dev/null 2>&1; then
	say "Build (a stapled $(basename "$DMG") already exists — skipped)"
	# The image is done but the item beside it may describe an older run;
	# regenerating is cheap and re-signs against the image that exists.
	"$ROOT/Scripts/appcast-entry.sh" "$DMG" "$NEXT_VERSION" "$NEXT_BUILD" >/dev/null
	echo "  regenerated dist/appcast-item.xml against it"
else
	"$ROOT/Scripts/release.sh"
fi

if grep 'REPLACE-ME' "$ROOT/dist/appcast-item.xml" >/dev/null; then
	fail "the appcast item is unsigned; publish-appcast.sh would refuse it. Is SPARKLE_BIN still valid?"
fi

# ----------------------------------------------------------- 4: push + tag

say "Pushing main and $TAG"
git -C "$ROOT" push --quiet origin main
if [[ -z "$(git -C "$ROOT" tag --list "$TAG")" ]]; then
	git -C "$ROOT" tag -a "$TAG" -m "Retreat $NEXT_VERSION"
fi
git -C "$ROOT" push --quiet origin "refs/tags/$TAG"
echo "  pushed."

# ------------------------------------------------------- 5: GitHub release

say "GitHub release"
if gh release view "$TAG" >/dev/null 2>&1; then
	echo "  $TAG already exists — ensuring the disk image is attached"
	gh release upload "$TAG" "$DMG" --clobber
else
	gh release create "$TAG" "$DMG" --title "Retreat $NEXT_VERSION" --generate-notes
fi

# ------------------------------------------------------------- 6: the feed

say "Publishing the appcast"
if curl -fsS "$FEED_URL" 2>/dev/null | grep "<sparkle:version>$NEXT_BUILD</sparkle:version>" >/dev/null; then
	echo "  the hosted feed already offers build $NEXT_BUILD — skipped."
else
	"$ROOT/Scripts/publish-appcast.sh" --yes
fi

trap - ERR

say "Shipped"
echo "  Retreat $NEXT_VERSION ($NEXT_BUILD)"
echo "  release: https://github.com/redspringxyz/retreat/releases/tag/$TAG"
echo "  feed:    $FEED_URL"
echo "  Next: the staged-update walkthrough in docs/design/updates.md proves"
echo "  the update path when the release after this one goes out."
