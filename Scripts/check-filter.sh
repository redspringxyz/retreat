#!/usr/bin/env bash
# Sample new connections on a signed test Mac. Never starts a Commitment.
set -euo pipefail
case "${1:-}" in
    baseline|narrow|apex|released) stage="$1" ;;
    *) echo "usage: bash Scripts/check-filter.sh baseline|narrow|apex|released" >&2; exit 64 ;;
esac
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
printf 'macOS,architecture,stage,host,expected,observed,curl_exit,http,seconds\n'
os="$(sw_vers -productVersion)"
arch="$(uname -m)"
for prefix in '' old. deep.old. new.; do
    host="${prefix}blocktest.retreat.computer"
    expected=allow
    case "$stage:$prefix" in
        apex:*|narrow:old.|narrow:deep.old.) expected=block ;;
    esac
    code=0
    metrics="$(curl -q -s --max-time 6 --max-filesize 512 -o "$work/body" \
        -w '%{http_code},%{time_total}' "https://$host/")" || code=$?
    observed=inconclusive
    if [[ "$code" == 0 && "${metrics%%,*}" == 200 && "$(cat "$work/body")" == "ok $host" ]]; then
        observed=answered
    elif [[ "$code" == 7 ]]; then
        observed=connection_failed
    fi
    printf '%s,%s,%s,%s,%s,%s,%s,%s\n' "$os" "$arch" "$stage" "$host" "$expected" "$observed" "$code" "$metrics"
done
