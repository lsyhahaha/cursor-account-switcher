#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

name="Cursor Account Switcher"
output_dir="$PWD/dist"
output="$output_dir/$name.dmg"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

if [[ -n "${SWITCHER_NOTARY_PROFILE:-}" && -z "${SWITCHER_SIGN_IDENTITY:-}" ]]; then
    echo "配置公证时也需设置 SWITCHER_SIGN_IDENTITY。" >&2
    exit 1
fi

staging="$scratch/staging"
mkdir -p "$staging" "$output_dir"
app="$staging/$name.app"
SWITCHER_UNIVERSAL=1 SWITCHER_APP_OUTPUT="$app" ./build.sh
codesign --verify --strict "$app"
lipo "$app/Contents/MacOS/Switcher" -verify_arch arm64 x86_64
ln -s /Applications "$staging/Applications"

image="$scratch/$name.dmg"
hdiutil create -quiet -volname "$name" -srcfolder "$staging" -format UDZO -ov "$image"
if [[ -n "${SWITCHER_SIGN_IDENTITY:-}" ]]; then
    codesign --timestamp --sign "$SWITCHER_SIGN_IDENTITY" "$image"
fi
if [[ -n "${SWITCHER_NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$image" --keychain-profile "$SWITCHER_NOTARY_PROFILE" --wait
    xcrun stapler staple "$image"
    xcrun stapler validate "$image"
fi
hdiutil verify -quiet "$image"
mv -f "$image" "$output"
shasum -a 256 "$output"
