#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# NEFQuickLook 一键彻底卸载脚本（Standalone）
# 用法：双击运行，或在终端执行：bash ~/Downloads/Uninstall-NEFQuickLook.command
# 非交互模式：bash Uninstall-NEFQuickLook.command --yes
# ==============================================================================

AUTO_YES=0
for arg in "$@"; do
    case "$arg" in
        -y|--yes) AUTO_YES=1 ;;
    esac
done

echo "============================================================"
echo "  NEFQuickLook 一键彻底卸载工具"
echo "============================================================"
echo ""
echo "即将执行以下清理步骤："
echo "  1. 退出正在运行的 NEFQuickLook 宿主应用与扩展进程"
echo "  2. 禁用并注销 Quick Look 缩略图与空格预览扩展"
echo "  3. 删除 /Applications/NEFQuickLook.app（及用户目录副本，如有）"
echo "  4. 清理偏好设置（app.nefquicklook）"
echo "  5. 重置系统 Quick Look 缓存并重启访达（Finder）"
echo ""

if [ "$AUTO_YES" -ne 1 ]; then
    read -r -p "确认继续卸载吗？[y/N] " REPLY
    case "$REPLY" in
        [yY]|[yY][eE][sS]) ;;
        *)
            echo ""
            echo "已取消卸载。"
            exit 0
            ;;
    esac
fi

echo ""
echo "==> [1/5] 正在退出 NEFQuickLook..."
osascript -e 'tell application id "app.nefquicklook" to quit' 2>/dev/null || true
sleep 0.5
pkill -x "NEFQuickLook" 2>/dev/null || true

echo "==> [2/5] 正在禁用并注销 Quick Look 扩展..."
pluginkit -e ignore -i app.nefquicklook.thumbnail 2>/dev/null || true
pluginkit -e ignore -i app.nefquicklook.preview 2>/dev/null || true
pluginkit -e ignore -i com.nefquicklook.app.thumbnail 2>/dev/null || true
pluginkit -e ignore -i com.nefquicklook.app.preview 2>/dev/null || true

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
for APP_PATH in "/Applications/NEFQuickLook.app" "$HOME/Applications/NEFQuickLook.app"; do
    if [ -d "$APP_PATH" ]; then
        pluginkit -r "$APP_PATH/Contents/PlugIns/NEFThumbnailExtension.appex" 2>/dev/null || true
        pluginkit -r "$APP_PATH/Contents/PlugIns/NEFPreviewExtension.appex" 2>/dev/null || true
        if [ -x "$LSREGISTER" ]; then
            "$LSREGISTER" -u "$APP_PATH" 2>/dev/null || true
        fi
    fi
done

echo "==> [3/5] 正在删除应用本体..."
REMOVED_ANY=0
for APP_PATH in "/Applications/NEFQuickLook.app" "$HOME/Applications/NEFQuickLook.app"; do
    if [ -d "$APP_PATH" ]; then
        if rm -rf "$APP_PATH" 2>/dev/null; then
            echo "    已删除：$APP_PATH"
        else
            echo "    需要管理员权限删除：$APP_PATH"
            sudo rm -rf "$APP_PATH"
            echo "    已删除：$APP_PATH"
        fi
        REMOVED_ANY=1
    fi
done
if [ "$REMOVED_ANY" -eq 0 ]; then
    echo "    未在 /Applications 或 ~/Applications 中找到 NEFQuickLook.app（可能已手动删除）。"
fi

echo "==> [4/5] 正在清理偏好设置..."
defaults delete app.nefquicklook 2>/dev/null || true
rm -f "$HOME/Library/Preferences/app.nefquicklook.plist" 2>/dev/null || true

echo "==> [5/5] 正在重启 Quick Look 服务、清空缩略图缓存并刷新访达..."
pkill -9 -f "NEFThumbnailExtension" 2>/dev/null || true
pkill -9 -f "NEFPreviewExtension" 2>/dev/null || true
pkill -9 -f "com.apple.quicklook.ThumbnailsAgent" 2>/dev/null || true
pkill -9 -f "QuickLookUIService" 2>/dev/null || true
qlmanage -r >/dev/null 2>&1 || true
qlmanage -r cache >/dev/null 2>&1 || true
killall Finder 2>/dev/null || true

echo ""
echo "============================================================"
echo "  NEFQuickLook 已彻底卸载完成！"
echo "============================================================"
echo ""
echo "提示："
echo "  • 如果你曾将 NEFQuickLook 加入开机登录项，可在"
echo "    「系统设置 → 通用 → 登录项与扩展」中确认已移除。"
echo "  • 如果此前停用了其他第三方 RAW 预览插件（如 Camera RawX），"
echo "    可在「系统设置 → 通用 → 登录项与扩展 → 快速查看」中重新勾选启用。"
echo ""

if [ "$AUTO_YES" -ne 1 ] && [ -t 0 ]; then
    read -r -p "按回车键退出..." _
fi
