#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="${SWITCHER_APP_OUTPUT:-build/Cursor Account Switcher.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
icon_dir=$(mktemp -d)
trap 'rm -rf "$icon_dir"' EXIT
mkdir "$icon_dir/AppIcon.iconset"
swift MakeIcon.swift "$icon_dir/source.png"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$icon_dir/source.png" --out "$icon_dir/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" "$icon_dir/source.png" --out "$icon_dir/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icon_dir/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
cp Info.plist "$app/Contents/Info.plist"
sources=(Switcher.swift BrowserLogin.swift AccountStore.swift CursorLauncher.swift QuotaClient.swift
         TraceStore.swift TraceSetup.swift TraceView.swift TraceUsage.swift CodexProfiles.swift CodexView.swift)
compile() {
    local arch="$1" output="$2"
    swiftc -parse-as-library -swift-version 5 -target "${arch}-apple-macos13.0" "${sources[@]}" -o "$output"
}

binary="$app/Contents/MacOS/Switcher"
if [[ "${SWITCHER_UNIVERSAL:-0}" == 1 ]]; then
    compile arm64 "$icon_dir/arm64"
    compile x86_64 "$icon_dir/x86_64"
    lipo -create "$icon_dir/arm64" "$icon_dir/x86_64" -output "$binary"
else
    compile "$(uname -m)" "$binary"
fi

if [[ -n "${SWITCHER_SIGN_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$SWITCHER_SIGN_IDENTITY" "$app"
else
    codesign --force --sign - "$app"
fi
