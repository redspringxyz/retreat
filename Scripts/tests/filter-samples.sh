#!/usr/bin/env bash
# No network. Supply three kinds of response through a fake command.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat > "$work/curl" <<'FAKE'
#!/usr/bin/env bash
set -eu
while [[ "$1" != -o ]]; do shift; done
file="$2"
host="${!#}"
host="${host#https://}"
host="${host%/}"
case "$host" in
    old.*) printf '000,0.018'; exit 7 ;;
    deep.old.*) printf '000,6.000'; exit 28 ;;
    *) printf 'ok %s\n' "$host" > "$file"; printf '200,0.160' ;;
esac
FAKE
chmod +x "$work/curl"
PATH="$work:$PATH" bash "$root/Scripts/check-filter.sh" narrow > "$work/sample"
grep ',narrow,old.blocktest.retreat.computer,block,connection_failed,7,000,' "$work/sample" >/dev/null
grep ',narrow,deep.old.blocktest.retreat.computer,block,inconclusive,28,000,' "$work/sample" >/dev/null
grep ',narrow,new.blocktest.retreat.computer,allow,answered,0,200,' "$work/sample" >/dev/null
echo "Synthetic connection sample checks passed."
