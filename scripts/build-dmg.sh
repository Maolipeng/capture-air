#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

app_path="$PWD/dist/拾屏.app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist 2>/dev/null || echo '0.1.0')"

package_current_app() {
    local arch_label="$1"
    if [[ ! -d "$app_path" ]]; then
        echo "error: $app_path not found" >&2
        exit 1
    fi

    local dmg_path="$PWD/dist/CaptureAir-v${version}-${arch_label}.dmg"
    local zip_path="$PWD/dist/CaptureAir-v${version}-${arch_label}.zip"

    (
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
    )

    printf 'DMG (%s): %s\nZIP (%s): %s\n' "$arch_label" "$dmg_path" "$arch_label" "$zip_path"
}

if [[ "${SKIP_BUILD:-0}" == 1 ]]; then
    detected_archs="$(lipo -archs "$app_path/Contents/MacOS/CaptureAir" 2>/dev/null || uname -m)"
    if [[ "$detected_archs" == *"arm64"* && "$detected_archs" == *"x86_64"* ]]; then
        arch_label="universal"
    else
        arch_label="${detected_archs// /-}"
    fi
    package_current_app "$arch_label"
    exit 0
fi

# Default: build BOTH Apple Silicon (arm64) and Universal (arm64 + x86_64) installers.
# Overrides:
#   CAPTURE_AIR_PACKAGE_TARGETS=arm64|universal|all
#   CAPTURE_AIR_UNIVERSAL=0 (arm64 only) / CAPTURE_AIR_UNIVERSAL=1 (universal only)
targets="${CAPTURE_AIR_PACKAGE_TARGETS:-}"
if [[ -z "$targets" ]]; then
    if [[ -n "${CAPTURE_AIR_UNIVERSAL+x}" ]]; then
        if [[ "$CAPTURE_AIR_UNIVERSAL" == 1 ]]; then
            targets="universal"
        else
            targets="arm64"
        fi
    else
        targets="all"
    fi
fi

case "$targets" in
    all)
        build_list=(arm64 universal)
        ;;
    arm64|x86_64|universal)
        build_list=("$targets")
        ;;
    *)
        echo "error: unsupported CAPTURE_AIR_PACKAGE_TARGETS='$targets' (expected all, arm64, x86_64, or universal)" >&2
        exit 1
        ;;
esac

for arch in "${build_list[@]}"; do
    printf '==> Building %s bundle...\n' "$arch"
    CAPTURE_AIR_ARCH="$arch" CAPTURE_AIR_UNIVERSAL=0 ./scripts/build-app.sh >/dev/null
    package_current_app "$arch"
done
