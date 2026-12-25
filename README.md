# NEFQuickLook（Pre-release）— 老版本 macOS 专用超高速尼康 HE / HE★ RAW 快速查看插件

![Status: Pre-release](https://img.shields.io/badge/status-Pre--release-orange) ![Platform: Legacy macOS 13–15](https://img.shields.io/badge/macOS-13%E2%80%9315%20%E8%80%81%E7%89%88%E6%9C%AC%E4%B8%93%E7%94%A8-blue) ![Arch: Universal arm64 + x86_64](https://img.shields.io/badge/arch-Universal%20(arm64%20%2B%20x86__64)-lightgrey)

> 当前项目处于 **Pre-release（预发布）** 阶段，采用本地 ad-hoc 签名（暂未购置付费 Apple Developer ID 签名与公证），提供 **预编译 `.dmg` 直接下载** 与 **本地 3 秒源码编译** 两种安装方式。

> [!WARNING]
> **仅供老版本 macOS 使用（新版 macOS 请勿安装）**
>
> 本项目专为**尚未内置原生尼康 HE / HE★ 等新型 RAW 快速查看支持的老版本 macOS**（如 macOS 13 Ventura – macOS 15 Sequoia，视具体系统版本与相机机型支持情况而定）打造。
>
> **较新版本的 macOS 已经自带原生的尼康 RAW 预览工具。在已具备原生预览支持的新版 macOS 上安装或启用本插件，可能会导致与系统原生预览引擎发生冲突（如路由冲突、缩略图或空格预览异常）。** 如果你的 macOS 已经可以原生预览你的尼康 RAW 文件，请直接使用系统自带预览，无需安装本插件；若已安装并出现冲突，请下载 Releases 中的 `Uninstall-NEFQuickLook.command` 或执行 `make uninstall` 彻底卸载。

专为老版本 macOS（macOS 13 Ventura – macOS 15 Sequoia 等缺乏原生 HE/HE★ RAW 预览支持的系统）打造的极简、极速尼康 `.NEF` / `.NEFX` / `.NRW`（Z9 / Z8 / Z6III / Zf / Z50II / Z5II 的 **HE**、**HE★**、**HLG 10-bit HEIF**、**NX Studio 编辑流**、**像素移位 `.NEFX`** 以及传统无损 NEF）访达预览插件。

仅聚焦两项核心功能：**访达小图缩略图** + **空格大图预览**。宿主应用默认静默驻留右上角菜单栏（0.0% 后台 CPU），按需打开苹果工业风双主题仪表盘进行接管、测速与路由诊断。

<p align="center">
  <img src="docs/preview.png" alt="NEFQuickLook 主仪表盘与实机尼康 Z8 HE★ 诊断示例" width="760" />
</p>

---

## 为什么比 Camera RawX 更快、更接近 macOS 原生体验？

1. **纯 C 预读合并 TIFF/BigTIFF/SubIFD/MakerNote 头解析（`< 0.1 ms`，~1 次 I/O）**
   - 通过单次 64 KB 文件头预读缓冲 + 16 KB 滑窗读取元数据，**完全跳过** 20–60 MB 的 TicoRAW 传感器数据流，在 **NAS / SMB / 读卡器** 等高延迟卷上同样毫秒级响应。
   - 不做昂贵的 RAW 去马赛克（Demosaicing），毫秒级定位尼康相机内嵌预览流，并自动优先识别 **NX Studio 编辑/裁切预览流** 与 **`.NEFX` 像素移位 BigTIFF**。
2. **访达缩略图智能选流 & 可选极简格式微角标（`QLThumbnailProvider`，`~2–5 ms`）**
   - 自动避开尼康 160×120 带黑边的 4:3 小缩略图，优先挑选最接近目标尺寸的中等预览流（`PreviewImage`，约 1632×1088 / 200 KB），并在检测到 NAS / SMB 远程卷时自动启用省流策略，避免拉取数 MB 全尺寸图。
   - 配合 Apple Silicon 硬件加速 `CGImageSourceCreateThumbnailAtIndex` 按精确长宽比输出；可在设置菜单中按需开启克制工业风右下角微角标（`HE★` / `HE` / `HLG` / `NEFX` / `NEF`，默认关闭，小列表图标 `< 96 px` 自动隐藏）。
3. **空格大图零重编码直通（Data-Based `QLPreviewProvider`，`~1–3 ms`）**
   - 单次 `open()` 完成头解析与全尺寸 `JpgFromRaw` / `HLG 10-bit HEIF` 字节流直通，完整校验 HEIF `pitm`/`ipma`/`irot`/`clap` 旋转与裁切框，以**零解码、零重编码**方式移交给 macOS 原生图片快速查看引擎。
   - **100% 原生 Quick Look 交互体验**：直接使用系统原生窗口动效、双指触控板捏合缩放、实况文本（Live Text）、抠图复制主体、标记、旋转、分享和方向键极速切图。
4. **自动修复竖拍方向与 Adobe RGB 色彩**
   - 尼康内嵌 `JpgFromRaw` 往往不含 EXIF APP1 旋转方向与 Adobe RGB ICC，导致普通提取器竖拍横躺或偏灰。
   - 本插件在单次 `pread()` 内存拼接阶段自动注入/原位修正 36 字节标准 EXIF APP1 `Orientation` 与系统 `Adobe RGB (1998)` / 内嵌 `0x8773` ICC 配置文件（仍保持零像素重编码）。
5. **纯 C + Objective-C 编译，零 Swift 运行时启动开销**
   - 单个 `.appex` 扩展二进制极小，冷启动几乎无感知，兼容 Apple Silicon (`arm64`) 与 Intel (`x86_64`) 通用架构。

---

## 下载与安装

### 方式一：直接下载预编译 `.dmg`（免编译，适合普通用户）

可以从 [GitHub Releases（Pre-release）](https://github.com/NakanoScott/NEFQuickLook/releases) 直接下载 Universal Binary 通用安装包（兼容 Apple Silicon 与 Intel）：

1. 打开 `NEFQuickLook-v1.6.0-macOS-Universal.dmg`，将 `NEFQuickLook.app` 拖入 **Applications（应用程序）** 文件夹。
2. **清除系统隔离属性（关键一步）**：
   - 由于当前预发布版使用本地 ad-hoc 签名，尚未经过 Apple Developer ID 公证，通过浏览器下载的 `.dmg` 会被 macOS Gatekeeper 标记 `com.apple.quarantine` 隔离属性。
   - 相比普通独立应用，macOS 对包含 Quick Look `.appex` 系统扩展的应用校验更严格——**若不解除隔离属性，Apple Silicon 机型会提示「已损坏，无法打开」，或系统 `PlugInKit` 会静默拒绝加载预览扩展**。
   - 请在「终端」执行以下一行命令解除隔离：
     ```bash
     xattr -dr com.apple.quarantine /Applications/NEFQuickLook.app
     ```
3. 打开 `/Applications/NEFQuickLook.app`（默认静默驻留在右上角菜单栏），点击右上角菜单栏图标 → **「一键接管 .NEF」**，然后按下方步骤在系统设置中确认勾选扩展。

### 方式二：从源码本地 3 秒编译（无需完整版 Xcode，无 Gatekeeper 隔离问题）

如果你希望自行从源码构建、跳过网络下载的 `quarantine` 隔离限制，只需系统自带的 macOS Command Line Tools 即可 3 秒编译并自动完成注册：

```bash
# 1. 编译通用版 NEFQuickLook.app 并运行完整自动化测试与测速
make test

# 2. 安装到 /Applications/NEFQuickLook.app 并注册两个快速查看扩展
make install
```

### 启用与切换（如果之前装过 Camera RawX）

1. 打开 **系统设置 → 通用 → 登录项与扩展 → 快速查看（Quick Look）**。
2. **勾选开启** `NEFQuickLook` 下的两个扩展（缩略图与预览）。
3. 如果之前装过 **Camera RawX**，请在同一列表里**取消勾选 Camera RawX**，避免系统优先路由到旧插件。
4. 若之前打不开的目录仍显示旧空白图标，运行以下命令刷新访达缓存（或在 `NEFQuickLook.app` 右上角设置悬浮菜单 / 菜单栏中点击「清空缓存并刷新访达」）：

```bash
qlmanage -r && qlmanage -r cache && killall Finder
```

启用完成后可随时关闭 `NEFQuickLook.app`，系统会按需拉起沙盒扩展，平时不占内存。

---

## 实测你自己的尼康 HE★ .NEF 文件

- **图形界面测速**：打开 `/Applications/NEFQuickLook.app`，直接把任意尼康 `.NEF` 照片拖进窗口底部的诊断区，即可看到相机型号、压缩模式（HE★ / HE / Lossless）、方向、色彩空间以及实测毫秒级耗时。
- **命令行批量测速**：

```bash
./build/nef-inspect /path/to/DSC_0001.NEF /path/to/DSC_0002.NEF
```

---

## 项目结构

```text
├── Core/
│   ├── nef_parser.{h,c}           # 纯 C 零拷贝 TIFF/BigTIFF/SubIFD/MakerNote 解析器
│   └── nef_jpeg_patch.{h,c}       # 零解码/零重编码 EXIF Orientation + APP2 ICC 拼接/原位修正器
├── Extensions/
│   ├── Common/NEFBridge.{h,m}     # CoreGraphics/ImageIO 桥接与系统 Adobe RGB ICC 缓存
│   ├── Common/Extension.entitlements
│   ├── ThumbnailExtension/        # 访达缩略图扩展 (com.apple.quicklook.thumbnail)
│   └── PreviewExtension/          # 空格大图扩展 (com.apple.quicklook.preview, QLIsDataBasedPreview)
├── HostApp/                       # 极简原生 AppKit 宿主应用（状态检测、一键配置、拖拽测速）
├── Tools/nef_inspect.m            # 命令行诊断与批量测速工具
├── Tests/test_nef_core.m          # 自动化测试套件（含 30MB Z8 HE★ 仿真、8 方向、Adobe RGB/P3、异常安全）
├── scripts/                       # build.sh / install.sh / uninstall.sh / Uninstall-NEFQuickLook.command / gen_icon.m
└── Makefile
```

## 卸载

### 方式一：一键卸载脚本（推荐 `.dmg` 安装用户）

在 [GitHub Releases](https://github.com/NakanoScott/NEFQuickLook/releases) 页面下载独立的 `Uninstall-NEFQuickLook.command` 一键卸载脚本：

- **最省事用法（免改权限、免弹窗）**：下载后打开「终端」，直接执行：
  ```bash
  bash ~/Downloads/Uninstall-NEFQuickLook.command
  ```
- **双击运行用法**：如果希望在访达中直接双击运行，由于浏览器下载的 `.command` 脚本默认不带执行权限且会被 macOS 加上隔离属性，请先在终端放行一次再双击：
  ```bash
  xattr -d com.apple.quarantine ~/Downloads/Uninstall-NEFQuickLook.command
  chmod +x ~/Downloads/Uninstall-NEFQuickLook.command
  ```

脚本会自动完成：退出应用 → 注销两个 Quick Look 扩展 → 删除 `/Applications/NEFQuickLook.app` → 清理偏好设置 → 清空系统缩略图缓存并刷新访达（运行前会有二次确认，也可附加 `--yes` 跳过确认）。

### 方式二：源码目录命令行卸载

```bash
make uninstall
```
