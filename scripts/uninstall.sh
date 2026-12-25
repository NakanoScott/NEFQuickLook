#!/usr/bin/env bash
set -euo pipefail

DST_APP="/Applications/NEFQuickLook.app"

echo "==> Disabling and removing Quick Look extensions..."
pluginkit -e ignore -i app.nefquicklook.thumbnail 2>/dev/null || true
pluginkit -e ignore -i app.nefquicklook.preview 2>/dev/null || true
pluginkit -e ignore -i com.nefquicklook.app.thumbnail 2>/dev/null || true
pluginkit -e ignore -i com.nefquicklook.app.preview 2>/dev/null || true
pluginkit -r "$DST_APP/Contents/PlugIns/NEFThumbnailExtension.appex" 2>/dev/null || true
pluginkit -r "$DST_APP/Contents/PlugIns/NEFPreviewExtension.appex" 2>/dev/null || true

if [ -d "$DST_APP" ]; then
    echo "==> Removing $DST_APP..."
    rm -rf "$DST_APP"
fi

echo "==> Restarting Quick Look daemons & resetting cache..."
pkill -9 -f "NEFThumbnailExtension" 2>/dev/null || true
pkill -9 -f "NEFPreviewExtension" 2>/dev/null || true
pkill -9 -f "com.apple.quicklook.ThumbnailsAgent" 2>/dev/null || true
pkill -9 -f "QuickLookUIService" 2>/dev/null || true
qlmanage -r >/dev/null 2>&1 || true
qlmanage -r cache >/dev/null 2>&1 || true

echo "卸载完成。如需重新启用 Camera RawX，可执行："
echo "  pluginkit -e use -i com.anogeissus.CameraRawX.RawThumbnail"
echo "  pluginkit -e use -i com.anogeissus.CameraRawX.RawQuickLook"
