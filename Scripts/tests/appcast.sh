#!/usr/bin/env bash
# Exercise the complete publisher against local fake curl and wrangler commands.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work"/{Scripts,dist,bin}
cp "$root/Scripts/publish-appcast.sh" "$work/Scripts/"
cd "$work"
export PATH="$work/bin:$PATH" CLOUDFLARE_ACCOUNT_ID=fixture
cat >bin/wrangler <<'FAKE'
#!/usr/bin/env bash
set -eu
[[ "$4" == */appcast.xml && "$5" == --file ]]
cp "$6" published.xml
FAKE
cat >bin/curl <<'FAKE'
#!/usr/bin/env bash
set -eu
[[ "$*" == *example.invalid* ]] && exit 0
[[ "$HTTP" == offline ]] && exit 22
if [[ -e published.xml ]]; then
    cp published.xml "${!#}"
else
    cp hosted.xml "${!#}"
    if [[ "${!#}" == */recheck.xml && "$HTTP" == race ]]; then
        echo '<!-- changed -->' >> "${!#}"
    fi
    printf '%s' "${HTTP/race/200}"
fi
FAKE
chmod +x bin/{curl,wrangler}
cat >dist/appcast-item.xml <<'XML'
<item>
    <sparkle:shortVersionString>2.0</sparkle:shortVersionString>
    <sparkle:version>5</sparkle:version>
    <enclosure url="https://example.invalid/Retreat.dmg" sparkle:edSignature="fake"/>
</item>
XML
publish() {
    HTTP="$1" bash Scripts/publish-appcast.sh --yes "${@:2}" >log 2>&1
}
refuse() {
    if publish "$@" || [[ -f published.xml ]]; then
        cat log
        exit 1
    fi
}
echo 'invalid xml' > hosted.xml
refuse offline --initialize
refuse 500 --initialize
refuse 404
refuse 200
publish 404 --initialize || { cat log; exit 1; }
mv published.xml hosted.xml
refuse 200
sed -i.bak -e 's/>5</>4</' -e 's@updates.retreat.computer@old.example.invalid@' hosted.xml
refuse race
publish 200 || { cat log; exit 1; }
grep '<sparkle:version>4</sparkle:version>' published.xml >/dev/null
grep '<sparkle:version>5</sparkle:version>' published.xml >/dev/null
grep '<link>https://updates.retreat.computer/appcast.xml</link>' published.xml >/dev/null
echo "Appcast publication checks passed."
