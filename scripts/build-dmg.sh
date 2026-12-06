#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ "${SKIP_BUILD:-0}" != 1 ]]; then
    ./scripts/build-app.sh
fi

app_path="$PWD/dist/拾屏.app"
if [[ ! -d "$app_path" ]]; then
    echo "error: $app_path not found" >&2
    exit 1
fi

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist 2>/dev/null || echo '0.1.0')"
if [[ "${CAPTURE_AIR_UNIVERSAL:-0}" == 1 ]]; then
    arch_label="universal"
else
    arch_label="$(uname -m)"
fi

dmg_path="$PWD/dist/CaptureAir-v${version}-${arch_label}.dmg"
zip_path="$PWD/dist/CaptureAir-v${version}-${arch_label}.zip"

staging="$(mktemp -d "$PWD/dist/.dmg-staging.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT

ditto "$app_path" "$staging/拾屏.app"
ln -s /Applications "$staging/Applications"

rm -f "$dmg_path" "$zip_path"

# Build compressed read-only DMG with Applications drag-to-install shortcut.
hdiutil create \
    -volname "拾屏 Capture Air" \
    -srcfolder "$staging" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$dmg_path" >/dev/null

# Also build a Finder/GitHub-Release friendly ZIP archive preserving macOS signatures.
ditto -c -k --sequesterRsrc --keepParent "$app_path" "$zip_path"

printf 'DMG: %s\nZIP: %s\n' "$dmg_path" "$zip_path"
