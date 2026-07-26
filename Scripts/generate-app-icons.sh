#!/bin/zsh

set -euo pipefail

repo_root=${0:A:h:h}
source_svg="$repo_root/docs/design/brand/retreat-app-icon.svg"
icon_set="$repo_root/Retreat/Retreat/Assets.xcassets/AppIcon.appiconset"
master_png="$icon_set/retreat-icon-1024.png"
renderer="$repo_root/Scripts/render-app-icon.swift"
module_cache="/private/tmp/retreat-swift-module-cache"

if [[ ! -f "$source_svg" ]]; then
  print -u2 "Missing icon source: $source_svg"
  exit 1
fi

mkdir -p "$module_cache"
xcrun swift -module-cache-path "$module_cache" "$renderer" "$master_png"

typeset -A sizes=(
  retreat-icon-16.png 16
  retreat-icon-16@2x.png 32
  retreat-icon-32.png 32
  retreat-icon-32@2x.png 64
  retreat-icon-128.png 128
  retreat-icon-128@2x.png 256
  retreat-icon-256.png 256
  retreat-icon-256@2x.png 512
  retreat-icon-512.png 512
)

for filename pixels in ${(kv)sizes}; do
  /usr/bin/sips --resampleHeightWidth "$pixels" "$pixels" "$master_png" \
    --out "$icon_set/$filename" >/dev/null
done

print "Generated macOS AppIcon assets for $source_svg"
