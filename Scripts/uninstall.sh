#!/usr/bin/env bash
#
# The supported uninstall's privileged half, from a terminal (ADR 0001,
# ticket 0016).
#
#   sudo ./Scripts/uninstall.sh                    # find Retreat.app itself
#   sudo ./Scripts/uninstall.sh /path/to/Retreat.app
#
# The in-app action (Settings ▸ About ▸ Uninstall Retreat…) does the two steps
# only the app bundle can do — deactivating the system extension and
# unregistering the launch daemon — and then hands over this same command,
# because the daemon's Commitment records are root-owned.
#
# **It refuses while a Commitment is active, and the refusal is not here.** This
# script is a wrapper: the decision is made inside RetreatDaemon, which asks the
# running authority over XPC and, if it is not running, reads the root-owned
# durable record. Deleting this script, or never using it, gets nobody a
# weakened Commitment (story 61).
#
# Exit codes come straight from the daemon: 0 removed, 3 refused because a
# Commitment is active or unreadable, 4 permitted but something is still there,
# 77 not run as root.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

APP="${1:-}"
if [[ -z "$APP" ]]; then
	for candidate in \
		"/Applications/Retreat.app" \
		"$ROOT/.build/dev-daemon/Build/Products/Debug/Retreat.app" \
		"$ROOT/.build/release/stage/Retreat.app"; do
		if [[ -d "$candidate" ]]; then
			APP="$candidate"
			break
		fi
	done
fi

if [[ -z "$APP" || ! -d "$APP" ]]; then
	cat >&2 <<'MESSAGE'
error: could not find Retreat.app.

Pass its path:
    sudo ./Scripts/uninstall.sh /path/to/Retreat.app

If the app is already in the Trash, the daemon binary went with it. Retreat's
records are still at /Library/Application Support/Retreat; recover a copy of
Retreat.app to remove them the supported way.
MESSAGE
	exit 66
fi

# Inside the daemon's app-like wrapper, which is where it lives so it can embed
# a provisioning profile (issue #82, docs/distribution.md).
DAEMON="$APP/Contents/Library/Helpers/RetreatDaemon.app/Contents/MacOS/RetreatDaemon"
[[ -x "$DAEMON" ]] || {
	echo "error: no RetreatDaemon inside $APP" >&2
	exit 66
}

exec "$DAEMON" --uninstall
