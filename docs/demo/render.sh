#!/bin/bash
# Regenerates the NtfyBar demo from scratch: compile the app's real NtfyBarCore and app modules, then kit + scene,
# render frames offscreen (no window is ever shown, nothing is clicked or captured, the installed app is never launched), encode.
# One command: ./render.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KIT="${KIT:-$HERE}"; [ -f "$KIT/DemoKit.swift" ] || KIT="$HERE/../kit"          # repo: kit is vendored next to this file
APP="${APP_SRC:-$HERE/../..}"                                                   # repo: docs/demo -> repo root
GIF="${GIF:-$HERE/../demo.gif}"                                                 # repo: docs/demo.gif
BUILD="${BUILD:-${TMPDIR:-/tmp}/ntfybar-demo}"                                  # never inside the repo (hundreds of MB of frames)
mkdir -p "$BUILD"
# NtfyBarCore is a Swift 6 module of its own (all logic: PopupContent, StatusSummary, SafeOpen ...); the app view files import it.
swiftc -swift-version 6 -Onone -parse-as-library -module-name NtfyBarCore -emit-module -emit-module-path "$BUILD/NtfyBarCore.swiftmodule" \
  -emit-library -static -o "$BUILD/libNtfyBarCore.a" $(find "$APP/Sources/NtfyBarCore" -name '*.swift' | sort)
# The look: the package at the version SwiftPM fetched (`swift build` once first), as a static module.
"${PDS:-$APP/.build/checkouts/PadinaDesignSystem}/Scripts/build-module.sh" "$BUILD/pds" "$(uname -m)-apple-macos14"
# Sparkle is linked by the app target. The demo omits the app entry point.
SPARKLE="${SPARKLE:-$APP/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64}"
swiftc -swift-version 5 -parse-as-library -Onone -enable-testing -module-name NtfyBarApp -emit-module -emit-module-path "$BUILD/NtfyBarApp.swiftmodule" \
  -emit-library -static -o "$BUILD/libNtfyBarApp.a" -I "$BUILD" -I "$BUILD/pds" -F "$SPARKLE" \
  $(find "$APP/Sources/NtfyBarApp" -name '*.swift' ! -name Entry.swift | sort)
swiftc -swift-version 5 -parse-as-library -O -I "$BUILD" -L "$BUILD" -lNtfyBarApp -lNtfyBarCore -licucore -I "$BUILD/pds" -L "$BUILD/pds" -lPadinaDesignSystem \
  -F "$SPARKLE" -framework Sparkle -Xlinker -rpath -Xlinker "$SPARKLE" -o "$BUILD/demo" \
  "$KIT/DemoKit.swift" "$HERE/scene.swift"
rm -rf "$BUILD/frames"
rm -rf "$BUILD/cfg" "$BUILD/home"                                                # throwaway config, history and preferences
NTFYBAR_ASSETS="$APP/Assets/icons" NTFYBAR_CONFIG_DIR="$BUILD/cfg" CFFIXED_USER_HOME="$BUILD/home" \
  "$BUILD/demo" "$BUILD/frames" 30 -AppleLocale en_US -AppleLanguages "(en)"
POSTER=${POSTER:-144}  # t = 4.8 s: popup fully in (scene 2, 2.4 s in), bell "1", caption settled, no cursor yet (scene 3 starts 5.4 s)
"$KIT/encode.sh" "$BUILD/frames" "$GIF" "${MP4:-}" "${WEBP:-}" "${POSTER:-}"
rm -rf "$BUILD/frames"                                                            # only after a successful encode (set -e)
