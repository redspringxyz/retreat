#!/usr/bin/env bash
#
# Local development loop for Retreat's privileged Commitment authority.
#
# In production the daemon is registered with SMAppService from the app bundle
# and approved by the user in System Settings (ticket 0012). That path needs a
# Developer ID signature and a human at the keyboard, so during development we
# load the same executable and the same launchd job by hand.
#
#   ./Scripts/dev-daemon.sh build       # build Retreat.app (as you, not root)
#   sudo ./Scripts/dev-daemon.sh load   # install + bootstrap the launch daemon
#   ./Scripts/dev-daemon.sh status      # launchd state + a real XPC status()
#   ./Scripts/dev-daemon.sh validate    # run the end-to-end enforcement check
#   sudo ./Scripts/dev-daemon.sh unload # bootout + remove it
#
# `load` is not a way to weaken anything: the daemon it starts exposes only the
# operations in RetreatIPC's DaemonOperation, none of which can shorten, shrink,
# or stop a Commitment (ADR 0004).

set -euo pipefail

LABEL="com.redspring.Retreat.daemon"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED="$ROOT/.build/dev-daemon"
APP="$DERIVED/Build/Products/Debug/Retreat.app"
# The daemon ships wrapped in an app-like bundle so it can embed a provisioning
# profile (issue #82). The wrapper travels as a unit here too: copying the bare
# executable out of it would leave the restricted entitlement unvouched-for, and
# AMFI kills that daemon at exec. Since issue #88 the wrapper also holds its own
# copy of the system extension — NEFilterManager resolves the provider inside the
# calling process's bundle — which is another thing `ditto`ing the whole bundle
# preserves and copying the executable would lose.
BUILT_BUNDLE="$APP/Contents/Library/Helpers/RetreatDaemon.app"
BUILT_BINARY="$BUILT_BUNDLE/Contents/MacOS/RetreatDaemon"
BUNDLED_PLIST="$APP/Contents/Library/LaunchDaemons/$LABEL.plist"
INSTALLED_BUNDLE="/Library/PrivilegedHelperTools/$LABEL.app"
INSTALLED_BINARY="$INSTALLED_BUNDLE/Contents/MacOS/RetreatDaemon"
INSTALLED_PLIST="/Library/LaunchDaemons/$LABEL.plist"

usage() {
	sed -n '3,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
	exit 64
}

require_root() {
	if [[ "$(id -u)" != "0" ]]; then
		echo "error: '$1' needs root — re-run with sudo." >&2
		exit 77
	fi
}

require_built() {
	if [[ ! -x "$BUILT_BINARY" ]]; then
		echo "error: no built daemon at $BUILT_BINARY" >&2
		echo "       run './Scripts/dev-daemon.sh build' first (without sudo)." >&2
		exit 66
	fi
}

cmd_build() {
	if [[ "$(id -u)" == "0" ]]; then
		echo "error: build as yourself, not root, or DerivedData ends up root-owned." >&2
		exit 77
	fi
	xcodebuild \
		-project "$ROOT/Retreat/Retreat.xcodeproj" \
		-scheme Retreat \
		-configuration Debug \
		-destination 'platform=macOS' \
		-derivedDataPath "$DERIVED" \
		build
	echo "Built $APP"
}

cmd_load() {
	require_root load
	require_built

	# The bundled property list points at a path inside the app bundle
	# (BundleProgram), which only SMAppService understands. For a hand-loaded
	# job, launchd needs an absolute Program.
	local staged
	staged="$(mktemp)"
	cp "$BUNDLED_PLIST" "$staged"
	/usr/libexec/PlistBuddy \
		-c "Delete :BundleProgram" \
		-c "Add :Program string $INSTALLED_BINARY" \
		-c "Delete :AssociatedBundleIdentifiers" \
		"$staged" >/dev/null

	install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
	# ditto, not install: the whole wrapper moves, signature, embedded profile
	# and all. Anything that copies the executable alone strips what authorizes
	# its entitlement.
	rm -rf "$INSTALLED_BUNDLE"
	ditto "$BUILT_BUNDLE" "$INSTALLED_BUNDLE"
	chown -R root:wheel "$INSTALLED_BUNDLE"
	install -o root -g wheel -m 644 "$staged" "$INSTALLED_PLIST"
	rm -f "$staged"

	launchctl bootout "system/$LABEL" 2>/dev/null || true
	launchctl bootstrap system "$INSTALLED_PLIST"
	echo "Loaded $LABEL. Try './Scripts/dev-daemon.sh status'."
}

cmd_unload() {
	require_root unload
	launchctl bootout "system/$LABEL" 2>/dev/null || true
	rm -f "$INSTALLED_PLIST"
	rm -rf "$INSTALLED_BUNDLE"
	# The bare executable a pre-issue-#82 dev loop installed, if this Mac ran one.
	rm -f "/Library/PrivilegedHelperTools/$LABEL"
	echo "Unloaded and removed $LABEL."
}

cmd_status() {
	echo "== launchd =="
	launchctl print "system/$LABEL" 2>/dev/null | sed -n '1,12p' \
		|| echo "$LABEL is not loaded."

	echo
	echo "== status() over XPC =="
	local client="$INSTALLED_BINARY"
	[[ -x "$client" ]] || client="$BUILT_BINARY"
	if [[ ! -x "$client" ]]; then
		echo "No RetreatDaemon binary available to ask." >&2
		exit 66
	fi
	# --report-status connects to the Mach service and prints the daemon's
	# answer. It is a read-only diagnostic: status() is the only thing it calls.
	"$client" --report-status
}

cmd_validate() {
	local client="$INSTALLED_BINARY"
	[[ -x "$client" ]] || client="$BUILT_BINARY"
	if [[ ! -x "$client" ]]; then
		echo "No RetreatDaemon binary available to ask." >&2
		exit 66
	fi
	# --validate asks the live daemon to run ticket 0007's end-to-end check: it
	# lends the content filter a temporary validation probe for a controlled
	# domain, tries to reach it, then tries the sibling that was never lent.
	# Exits 0 when the check passed, 2 when it ran and failed, 1 when the daemon
	# is unreachable.
	#
	# It cannot weaken anything. The probe is not a Scope, it expires on its
	# own, and the only thing a verdict can change is whether the daemon will
	# accept a *new* Commitment.
	"$client" --validate
}

cmd_logs() {
	log show --last "${1:-5m}" --predicate "process == \"RetreatDaemon\"" --info
}

case "${1:-}" in
build) cmd_build ;;
load) cmd_load ;;
unload) cmd_unload ;;
status) cmd_status ;;
validate) cmd_validate ;;
logs) cmd_logs "${2:-5m}" ;;
*) usage ;;
esac
