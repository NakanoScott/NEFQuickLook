#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC_APP="$ROOT_DIR/build/NEFQuickLook.app"
DST_APP="/Applications/NEFQuickLook.app"

if [ ! -d "$SRC_APP" ]; then
    echo "build/NEFQuickLook.app not found; building first..."
    "$ROOT_DIR/scripts/build.sh"
fi

echo "==> Cleaning old registrations if present..."
pluginkit -e ignore -i com.nefquicklook.app.thumbnail 2>/dev/null || true
pluginkit -e ignore -i com.nefquicklook.app.preview 2>/dev/null || true
if [ -d "$DST_APP/Contents/PlugIns/NEFThumbnailExtension.appex" ]; then
    pluginkit -r "$DST_APP/Contents/PlugIns/NEFThumbnailExtension.appex" 2>/dev/null || true
    pluginkit -r "$DST_APP/Contents/PlugIns/NEFPreviewExtension.appex" 2>/dev/null || true
fi

echo "==> Installing to $DST_APP..."
rm -rf "$DST_APP"
cp -R "$SRC_APP" "$DST_APP"
xattr -dr com.apple.quarantine "$DST_APP" 2>/dev/null || true

echo "==> Pausing conflicting Camera RawX extensions (if installed)..."
pluginkit -e ignore -i com.anogeissus.CameraRawX.RawThumbnail 2>/dev/null || true
pluginkit -e ignore -i com.anogeissus.CameraRawX.RawQuickLook 2>/dev/null || true

echo "==> Registering NEFQuickLook extensions with LaunchServices & PlugInKit..."
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DST_APP" 2>/dev/null || true
pluginkit -a "$DST_APP/Contents/PlugIns/NEFThumbnailExtension.appex"
pluginkit -a "$DST_APP/Contents/PlugIns/NEFPreviewExtension.appex"
pluginkit -e use -i app.nefquicklook.thumbnail
pluginkit -e use -i app.nefquicklook.preview

echo "==> Restarting Quick Look daemons & clearing caches..."
pkill -9 -f "RawX Thumbnail" 2>/dev/null || true
pkill -9 -f "RawX QuickLook" 2>/dev/null || true
pkill -9 -f "NEFThumbnailExtension" 2>/dev/null || true
pkill -9 -f "NEFPreviewExtension" 2>/dev/null || true
pkill -9 -f "com.apple.quicklook.ThumbnailsAgent" 2>/dev/null || true
pkill -9 -f "QuickLookUIService" 2>/dev/null || true
qlmanage -r >/dev/null 2>&1 || true
qlmanage -r cache >/dev/null 2>&1 || true

echo "==> Current PlugInKit status:"
pluginkit -m -A -D -v | grep -iE "app\.nefquicklook|CameraRawX" || true

echo ""
echo "安装并切换完成！"
echo "如果访达空格预览仍显示 Camera RawX，请打开："
echo "  系统设置 → 通用 → 登录项与扩展 → 快速查看（点击右侧 ⓘ）"
echo "勾选 NEFQuickLook 并取消勾选 Camera RawX，然后点击 NEFQuickLook 右上角设置菜单内的「清空缓存并刷新访达」。"
