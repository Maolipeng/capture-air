#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

# Opt in to a specific architecture via CAPTURE_AIR_ARCH (arm64 | x86_64 | universal)
# or legacy CAPTURE_AIR_UNIVERSAL=1. Default builds for the current host architecture.
architectures=()
target_arch="${CAPTURE_AIR_ARCH:-}"
if [[ -z "$target_arch" && "${CAPTURE_AIR_UNIVERSAL:-0}" == 1 ]]; then
    target_arch="universal"
fi
case "$target_arch" in
    universal)
        architectures=(--arch arm64 --arch x86_64)
        ;;
    arm64|x86_64)
        architectures=(--arch "$target_arch")
        ;;
    "")
        ;;
    *)
        echo "error: unsupported CAPTURE_AIR_ARCH='$target_arch' (expected arm64, x86_64, or universal)" >&2
        exit 1
        ;;
esac

# Prefer a stable non-revoked Apple Development certificate so macOS TCC
# screen-recording and Keychain permissions survive rebuilds.
if [[ -z "${CAPTURE_AIR_SIGN_IDENTITY:-}" ]]; then
    auto_identity="$(security find-identity -v -p codesigning 2>/dev/null \
        | grep '"Apple Development:' \
        | grep -v 'REVOKED' \
        | head -n 1 \
        | awk '{print $2}' || true)"
    sign_identity="${auto_identity:--}"
else
    sign_identity="$CAPTURE_AIR_SIGN_IDENTITY"
fi

# Edition: full (default) | lite
edition="${CAPTURE_AIR_EDITION:-full}"
case "$edition" in
    full)
        app_bundle_name="拾屏.app"
        info_plist="Resources/Info.plist"
        scratch_flags=()
        edition_swift_flags=()
        ;;
    lite)
        app_bundle_name="拾屏 Lite.app"
        info_plist="Resources/Info-Lite.plist"
        scratch_flags=(--scratch-path "$PWD/.build-lite")
        edition_swift_flags=(-Xswiftc -DCAPTURE_AIR_LITE)
        ;;
    *)
        echo "error: unsupported CAPTURE_AIR_EDITION='$edition' (expected full or lite)" >&2
        exit 1
        ;;
esac

swift_release_flags=(
    -Xswiftc -O
    -Xswiftc -whole-module-optimization
    -Xlinker -dead_strip
    "${edition_swift_flags[@]+"${edition_swift_flags[@]}"}"
)

swift build --configuration release "${scratch_flags[@]+"${scratch_flags[@]}"}" "${swift_release_flags[@]}" "${architectures[@]+"${architectures[@]}"}"
bin_path="$(swift build --configuration release "${scratch_flags[@]+"${scratch_flags[@]}"}" "${swift_release_flags[@]}" "${architectures[@]+"${architectures[@]}"}" --show-bin-path)"
destination="$PWD/dist/$app_bundle_name"
mkdir -p "$PWD/dist"
staging="$(mktemp -d "$PWD/dist/.capture-air.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/$app_bundle_name"

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin_path/CaptureAir" "$app/Contents/MacOS/CaptureAir"
# Strip local/debug symbols from __LINKEDIT before signing to shrink binary ~60%+ and speed up dyld load.
strip -x "$app/Contents/MacOS/CaptureAir"
install -m 644 "$info_plist" "$app/Contents/Info.plist"
install -m 644 Resources/CaptureAir.icns "$app/Contents/Resources/CaptureAir.icns"
for lproj in Resources/*.lproj; do
    if [[ -d "$lproj" ]]; then
        cp -R "$lproj" "$app/Contents/Resources/"
    fi
done
if [[ "$edition" == lite ]]; then
    sed -i '' 's/"拾屏"/"拾屏 Lite"/g' "$app/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
    sed -i '' 's/"Capture Air"/"Capture Air Lite"/g' "$app/Contents/Resources/en.lproj/InfoPlist.strings"
fi
codesign --force --sign "$sign_identity" "$app"
codesign --verify --strict "$app"

# Keep the previous bundle available until the replacement has been signed.
if [[ -e "$destination" ]]; then
    mv "$destination" "$staging/previous.app"
fi
if ! mv "$app" "$destination"; then
    if [[ -e "$staging/previous.app" ]]; then mv "$staging/previous.app" "$destination"; fi
    exit 1
fi

printf '%s\n' "$destination"
