#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/NEFQuickLook.app"
THUMB_APPEX="$APP_BUNDLE/Contents/PlugIns/NEFThumbnailExtension.appex"
PREV_APPEX="$APP_BUNDLE/Contents/PlugIns/NEFPreviewExtension.appex"

# Default to Universal Binary (Apple Silicon + Intel). Override with ARCHS="arm64" if desired.
ARCHS="${ARCHS:-arm64 x86_64}"
MIN_MACOS="${MIN_MACOS:-13.0}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

ARCH_FLAGS=()
for a in $ARCHS; do
    ARCH_FLAGS+=(-arch "$a")
done

COMMON_CFLAGS=(
    -O3
    -Wall -Wextra -Wno-unused-parameter
    -mmacosx-version-min="$MIN_MACOS"
    "${ARCH_FLAGS[@]}"
    -I"$ROOT_DIR/Core"
    -I"$ROOT_DIR/Extensions/Common"
)

OBJC_FLAGS=(
    -fobjc-arc
    -fmodules
    -fmodules-cache-path=/tmp/nefquicklook-modcache
)

echo "==> Cleaning previous build output..."
rm -rf "$BUILD_DIR"
mkdir -p \
    "$APP_BUNDLE/Contents/MacOS" \
    "$APP_BUNDLE/Contents/Resources" \
    "$THUMB_APPEX/Contents/MacOS" \
    "$PREV_APPEX/Contents/MacOS" \
    "$BUILD_DIR/tmp" \
    /tmp/nefquicklook-modcache

echo "==> Generating native macOS AppIcon.icns..."
clang -O2 -fobjc-arc -mmacosx-version-min="$MIN_MACOS" \
    -framework Foundation -framework CoreGraphics -framework ImageIO -framework UniformTypeIdentifiers \
    "$ROOT_DIR/scripts/gen_icon.m" -o "$BUILD_DIR/tmp/gen_icon"
"$BUILD_DIR/tmp/gen_icon" "$APP_BUNDLE/Contents/Resources/AppIcon.icns" "$BUILD_DIR/tmp/icon_512.png"

echo "==> Compiling NEFThumbnailExtension.appex ($ARCHS)..."
clang "${COMMON_CFLAGS[@]}" "${OBJC_FLAGS[@]}" \
    -fapplication-extension \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -framework Foundation \
    -framework CoreGraphics \
    -framework CoreText \
    -framework ImageIO \
    -framework UniformTypeIdentifiers \
    -framework QuickLookThumbnailing \
    "$ROOT_DIR/Core/nef_parser.c" \
    "$ROOT_DIR/Core/nef_jpeg_patch.c" \
    "$ROOT_DIR/Extensions/Common/NEFPrefs.m" \
    "$ROOT_DIR/Extensions/Common/NEFBridge.m" \
    "$ROOT_DIR/Extensions/ThumbnailExtension/NEFThumbnailProvider.m" \
    -o "$THUMB_APPEX/Contents/MacOS/NEFThumbnailExtension"
cp "$ROOT_DIR/Extensions/ThumbnailExtension/Info.plist" "$THUMB_APPEX/Contents/Info.plist"

echo "==> Compiling NEFPreviewExtension.appex ($ARCHS)..."
clang "${COMMON_CFLAGS[@]}" "${OBJC_FLAGS[@]}" \
    -fapplication-extension \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -framework Foundation \
    -framework CoreGraphics \
    -framework CoreText \
    -framework ImageIO \
    -framework UniformTypeIdentifiers \
    -framework QuickLookUI \
    -framework QuickLook \
    "$ROOT_DIR/Core/nef_parser.c" \
    "$ROOT_DIR/Core/nef_jpeg_patch.c" \
    "$ROOT_DIR/Extensions/Common/NEFBridge.m" \
    "$ROOT_DIR/Extensions/PreviewExtension/NEFPreviewProvider.m" \
    -o "$PREV_APPEX/Contents/MacOS/NEFPreviewExtension"
cp "$ROOT_DIR/Extensions/PreviewExtension/Info.plist" "$PREV_APPEX/Contents/Info.plist"

echo "==> Compiling Host App NEFQuickLook.app ($ARCHS)..."
clang "${COMMON_CFLAGS[@]}" "${OBJC_FLAGS[@]}" \
    -I"$ROOT_DIR/HostApp" \
    -framework Cocoa \
    -framework QuartzCore \
    -framework CoreGraphics \
    -framework CoreText \
    -framework ImageIO \
    -framework UniformTypeIdentifiers \
    -framework QuickLookThumbnailing \
    -framework ServiceManagement \
    "$ROOT_DIR/Core/nef_parser.c" \
    "$ROOT_DIR/Core/nef_jpeg_patch.c" \
    "$ROOT_DIR/Extensions/Common/NEFPrefs.m" \
    "$ROOT_DIR/Extensions/Common/NEFBridge.m" \
    "$ROOT_DIR/HostApp/NEFTheme.m" \
    "$ROOT_DIR/HostApp/NEFTelemetry.m" \
    "$ROOT_DIR/HostApp/NEFControls.m" \
    "$ROOT_DIR/HostApp/main.m" \
    -o "$APP_BUNDLE/Contents/MacOS/NEFQuickLook"
cp "$ROOT_DIR/HostApp/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

echo "==> Compiling CLI benchmark tool (build/nef-inspect)..."
clang -O3 -Wall -Wextra -Wno-unused-parameter -fobjc-arc \
    -mmacosx-version-min="$MIN_MACOS" \
    -I"$ROOT_DIR/Core" -I"$ROOT_DIR/Extensions/Common" \
    -framework Foundation -framework CoreGraphics -framework CoreText -framework ImageIO -framework UniformTypeIdentifiers \
    "$ROOT_DIR/Core/nef_parser.c" \
    "$ROOT_DIR/Core/nef_jpeg_patch.c" \
    "$ROOT_DIR/Extensions/Common/NEFBridge.m" \
    "$ROOT_DIR/Tools/nef_inspect.m" \
    -o "$BUILD_DIR/nef-inspect"

echo "==> Compiling automated test suite (build/test_nef_core)..."
clang -O2 -Wall -Wextra -Wno-unused-parameter -fobjc-arc \
    -mmacosx-version-min="$MIN_MACOS" \
    -I"$ROOT_DIR/Core" -I"$ROOT_DIR/Extensions/Common" \
    -framework Foundation -framework CoreGraphics -framework CoreText -framework ImageIO -framework UniformTypeIdentifiers \
    "$ROOT_DIR/Core/nef_parser.c" \
    "$ROOT_DIR/Core/nef_jpeg_patch.c" \
    "$ROOT_DIR/Extensions/Common/NEFPrefs.m" \
    "$ROOT_DIR/Extensions/Common/NEFBridge.m" \
    "$ROOT_DIR/Tests/test_nef_core.m" \
    -o "$BUILD_DIR/test_nef_core"

echo "==> Signing inside-out (identity: $SIGN_IDENTITY)..."
codesign --force --options runtime \
    --entitlements "$ROOT_DIR/Extensions/Common/Extension.entitlements" \
    --sign "$SIGN_IDENTITY" \
    "$THUMB_APPEX"

codesign --force --options runtime \
    --entitlements "$ROOT_DIR/Extensions/Common/Extension.entitlements" \
    --sign "$SIGN_IDENTITY" \
    "$PREV_APPEX"

codesign --force --options runtime \
    --sign "$SIGN_IDENTITY" \
    "$APP_BUNDLE"

echo "==> Verifying code signatures..."
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

rm -rf "$BUILD_DIR/tmp"
echo "==> Build complete: $APP_BUNDLE"
