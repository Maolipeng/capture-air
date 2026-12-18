#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

edition="${CAPTURE_AIR_EDITION:-full}"
case "$edition" in
    full)
        app_bundle_name="拾屏.app"
        artifact_prefix="CaptureAir"
        dmg_volname="拾屏 Capture Air"
        ;;
    lite)
        app_bundle_name="拾屏 Lite.app"
        artifact_prefix="CaptureAirLite"
        dmg_volname="拾屏 Lite Capture Air Lite"
        ;;
    *)
        echo "error: unsupported CAPTURE_AIR_EDITION='$edition' (expected full or lite)" >&2
        exit 1
        ;;
esac

app_path="$PWD/dist/$app_bundle_name"

package_current_app() {
    local arch_label="$1"
    if [[ ! -d "$app_path" ]]; then
        echo "error: $app_path not found" >&2
        exit 1
    fi

    codesign --verify --strict "$app_path"
    local binary="$app_path/Contents/MacOS/CaptureAir"
    local actual_archs
    actual_archs="$(lipo -archs "$binary")"
    if [[ "$arch_label" == universal ]]; then
        [[ " $actual_archs " == *" arm64 "* && " $actual_archs " == *" x86_64 "* ]] || {
            echo "Expected a universal binary, got $actual_archs" >&2
            exit 1
        }
    elif [[ "$actual_archs" != "$arch_label" ]]; then
        echo "Expected $arch_label, got $actual_archs" >&2
        exit 1
    fi
    local version
    version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_path/Contents/Info.plist")"
    local dmg_path="$PWD/dist/${artifact_prefix}-v${version}-${arch_label}.dmg"
    local zip_path="$PWD/dist/${artifact_prefix}-v${version}-${arch_label}.zip"

    (
        staging="$(mktemp -d "$PWD/dist/.dmg-staging.XXXXXXXX")"
        trap 'rm -rf "$staging"' EXIT

        ditto "$app_path" "$staging/$app_bundle_name"
        ln -s /Applications "$staging/Applications"

        local dmg_name="${dmg_path##*/}"
        local zip_name="${zip_path##*/}"
        local output
        output="$(mktemp -d "$PWD/dist/.package.XXXXXXXX")"
        trap 'rm -rf "$staging" "$output"' EXIT

        # Build a read-only LZMA-compressed DMG with the Applications shortcut.
        hdiutil create \
            -volname "$dmg_volname" \
            -srcfolder "$staging" \
            -ov \
            -format ULMO \
            "$output/$dmg_name" >/dev/null
        hdiutil verify "$output/$dmg_name" >/dev/null

        # Also build a Finder/GitHub-Release friendly ZIP archive preserving macOS signatures.
        ditto -c -k --sequesterRsrc --keepParent "$app_path" "$output/$zip_name"
        unzip -tq "$output/$zip_name" >/dev/null
        (cd "$output" && shasum -a 256 "$dmg_name" "$zip_name" > "$dmg_name.sha256")
        mv -f "$output/$dmg_name" "$output/$zip_name" "$output/$dmg_name.sha256" "$PWD/dist/"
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
    CAPTURE_AIR_EDITION="$edition" CAPTURE_AIR_ARCH="$arch" CAPTURE_AIR_UNIVERSAL=0 ./scripts/build-app.sh >/dev/null
    package_current_app "$arch"
done
