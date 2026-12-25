# NEFQuickLook 模块架构与设计规范指南（MODULE_GUIDE）

> **版本**：v1.6.0（Build 7）  
> **目标平台**：老版本 macOS（macOS 13 Ventura – macOS 15 Sequoia 等尚未原生支持尼康新型 RAW 预览的系统；Universal Binary: `arm64` + `x86_64`）。注意：新版 macOS 已内置原生预览工具，使用本插件可能产生冲突。  
> **支持格式**：`com.nikon.raw-image`（`.NEF`，完整覆盖 Z9 / Z8 / Z6III / Zf / Z50II / Z5II 的 **HE / HE★ / HLG 10-bit HEIF / NX Studio 编辑流** 及传统无损/压缩 NEF）、`com.nikon.nrw-raw-image`（`.NRW`）、`com.nikon.nefx-raw-image`（`.NEFX` 像素移位合并 RAW）  
> **核心定位**：面向老版本 macOS 的尼康 HE★ RAW 访达缩略图与空格大图预览插件，比 Camera RawX 更快、更轻、更接近 macOS 原生体验。

---

## 1. 整体架构概览

项目完全采用 **纯 C + Objective-C（ARC）** 编写，零 Swift 运行时启动开销，零第三方外部库依赖，无需完整版 Xcode，仅依赖 macOS Command Line Tools 即可在数秒内编译出完整的双架构通用 `.app` 与两个沙盒 `.appex` 扩展。

```text
┌─────────────────────────────────────────────────────────────────────────┐
│                        macOS Finder / Quick Look                        │
│     ThumbnailsAgent (ExtensionKit)          QuickLookUIService (UI)     │
└──────────────────┬────────────────────────────────────┬─────────────────┘
                   │ XPC (App Sandbox)                  │ XPC (App Sandbox)
                   ▼                                    ▼
┌────────────────────────────────────┐  ┌─────────────────────────────────┐
│  NEFThumbnailExtension.appex       │  │  NEFPreviewExtension.appex      │
│  (app.nefquicklook.thumbnail)      │  │  (app.nefquicklook.preview)     │
│  • QLThumbnailProvider             │  │  • QLPreviewProvider            │
│  • 多核并发 + Retina CTM 满幅绘制    │  │  • QLIsDataBasedPreview = true  │
│  • 选读 PreviewImage (~200KB)      │  │  • 零重编码直通 JpgFromRaw       │
└──────────────────┬─────────────────┘  └────────────────┬────────────────┘
                   └──────────────────┬──────────────────┘
                                      ▼
                   ┌─────────────────────────────────────┐
                   │   Extensions/Common/NEFBridge.{h,m} │
                   │   • 系统 Adobe RGB ICC 静态缓存      │
                   │   • ImageIO 硬件加速降采样 / 回退     │
                   │   • 精确长宽比拟合 NEFFitAspectSize   │
                   └──────────────────┬──────────────────┘
                                      ▼
                   ┌─────────────────────────────────────┐
                   │         Core/ (纯 C 零拷贝引擎)       │
                   │  • nef_parser.{h,c}   TIFF/MakerNote│
                   │  • nef_jpeg_patch.{h,c} EXIF/ICC拼接 │
                   │  • 仅 pread() 读头，零磁盘写入        │
                   └──────────────────┬──────────────────┘
                                      ▲
         ┌────────────────────────────┼────────────────────────────┐
         │                            │                            │
┌────────┴─────────────┐   ┌──────────┴──────────┐   ┌─────────────┴──────┐
│ HostApp/main.m       │   │ Tools/nef_inspect.m │   │ Tests/test_nef_core│
│ • 静默常驻菜单栏宿主  │   │ • CLI 诊断与批量测速 │   │ • 6 组自动化+500x  │
│ • 苹果工业×极客双主题 │   │                     │   │   零泄漏压测套件    │
│ • 悬浮设置与冲突接管  │   │                     │   │                    │
└──────────────────────┘   └─────────────────────┘   └────────────────────┘
```

---

## 2. 目录与模块职责清单

| 路径 | 模块职责 | 关键产物 / 符号 |
| :--- | :--- | :--- |
| `Core/nef_parser.{h,c}` | 纯 C 64KB 预读合并 + 16KB 滑窗 TIFF/BigTIFF/SubIFD/MakerNote + HLG HEIF (`pitm`/`ipco`/`ipma`/`ispe`/`irot`/`clap`) + NX 编辑流 / `.NEFX` 识别与 NAS 省流选流器 | `nef_parse_fd`, `nef_is_remote_volume_fd`, `nef_select_for_thumbnail_ex`, `nef_select_for_preview`, `nef_candidate_display_dimensions` |
| `Core/nef_jpeg_patch.{h,c}` | 零像素解码、零重编码的 JPEG EXIF APP1/APP2 修补器 + HLG HEIF 原样直通提取（支持最高 128 MB `.NEFX` 预览流） | `nef_extract_patched_jpeg_fd`, `nef_extract_patched_jpeg_file` |
| `Extensions/Common/NEFPrefs.{h,m}` | 宿主 App 与沙盒 `.appex` 共享偏好同步（缩略图微角标、高延迟卷省流加速） | `NEFPrefsThumbnailBadgeEnabled`, `NEFPrefsRemoteVolumeFastMode` |
| `Extensions/Common/NEFBridge.{h,m}` | C 引擎到 CoreGraphics / CoreText / ImageIO 桥接层（含 `NEFScopedFileDescriptor` 单次打开 RAII 与阳极黑微角标绘制） | `NEFScopedFileDescriptor`, `NEFDrawFormatBadgeInContext`, `NEFExtractPreviewDataWithOptions`, `NEFCreateDownsampledThumbnailForFormat` |
| `Extensions/Common/Extension.entitlements` | 两个 `.appex` 共用的严格 App Sandbox + 共享偏好只读权限声明 | `app-sandbox`, `files.user-selected.read-only`, `shared-preference.read-only` |
| `Extensions/ThumbnailExtension/` | 访达小图缩略图扩展（`com.apple.quicklook.thumbnail`） | `NEFThumbnailProvider`, `NEFDrawImageFillingContext` |
| `Extensions/PreviewExtension/` | 空格大图预览扩展（`com.apple.quicklook.preview`，支持 `UTTypeJPEG` 与 `UTTypeHEIC` 零解码直通） | `NEFPreviewProvider` (`QLIsDataBasedPreview = true`) |
| `HostApp/NEFTheme.{h,m}` | Apple Industrial × Geek Card 双主题 Token（自动/暗夜/浅灰）与零延迟富文本改色辅助 | `NEFTheme`, `NEFUpdateAttributedColor` |
| `HostApp/NEFTelemetry.{h,m}` | 纯 C `libproc` / Mach 遥测 + 单次 `pluginkit` 全盘动态竞争 RAW 扩展发现 | `NEFInspectExtensions`, `NEFCollectTelemetry`, `NEFRestartQuickLookDaemons` |
| `HostApp/NEFControls.{h,m}` | 全部自绘工业控件（24 段刻度条、暗房取景器、悬浮设置遮罩与卡片、矢量图标与开关） | `NEFBentoCardView`, `NEFSegmentedMeterView`, `NEFSettingsOverlayView`, `NEFViewfinderView` |
| `HostApp/main.m` & `Info.plist` | 静默常驻菜单栏的宿主 App 控制器（窗口编排、动画悬浮菜单与动态冲突接管） | `NEFAppDelegate` |
| `Tools/nef_inspect.m` | 命令行诊断、内嵌流（JPEG / HEIF）导出与毫秒级批量测速工具 | `build/nef-inspect` |
| `Tests/test_nef_core.m` | 仿真 Z8/Z9 HE★ + HLG HEIF 7 组端到端单测 + 500× 内存/FD/磁盘压测 | `build/test_nef_core` |
| `scripts/gen_icon.m` | 原生 CoreGraphics 极简阳极黑光学镜头+取景框图标生成器（直接输出 `.icns`） | `AppIcon.icns` |
| `scripts/build.sh` | 纯 `clang` 双架构通用编译与由内向外代码签名脚本 | `build/NEFQuickLook.app` |
| `scripts/install.sh` / `uninstall.sh` | 安装至 `/Applications`、接管冲突扩展、重启系统预览守护进程 | `make install` / `make uninstall` |

---

## 3. 核心技术方案详解

### 3.1 Nikon HE / HE★ 零拷贝头解析方案（`Core/nef_parser.c`）

- **跳过传感器主数据**：Nikon Z9 / Z8 / Z6III / Zf / Z50II 的 HE / HE★ 使用 intoPIX TicoRAW 小波压缩（TIFF `Compression = 34713`，Nikon MakerNote `0x0093 = 13 (HE)` / `14 (HE★)`）。解析器全程仅用 POSIX `pread()` 读取固定小栈缓冲（零 `malloc`），**完全不读取 20–60 MB 的 RAW 像素流**，单文件解析耗时 `< 0.06 ms`。
- **完整目录遍历与防崩溃保护**：
  - 同时兼容小端（`II`）、大端（`MM`）、Classic TIFF（magic `42`）与 BigTIFF（magic `43`）。
  - 递归遍历主 IFD 链（`IFD0 -> IFD1 -> ...`）、全部 `SubIFDs`（`0x014A`）、单条带 JPEG（`Compression = 6/7` + `0x0111`/`0x0117`）、`ExifIFD`（`0x8769`）、`InteropIFD`（`0xA005`）及 Nikon Type 1 / Type 2 / Type 3 `MakerNote`（`0x927C`）内部的 `PreviewIFD`（`0x0011`）。
  - 使用 `visited[64]` 已访问偏移表防止恶意循环 IFD 死循环，全部偏移与长度均做防整数溢出边界校验。
- **JPEG 候选流探测与分级选流策略**：
  - 对每个候选流验证 `FF D8` 魔数，并按段跳跃式读取直到 `SOF0..SOF3` 获取精确原始像素宽高，同时记录是否已含 `APP1 Exif` 和 `APP2 ICC_PROFILE`。
  - **访达缩略图选流（`nef_select_for_thumbnail`）**：
    - 强制过滤 `max(w, h) < 400` 的超小缩略图（避免尼康 160×120 4:3 小图自带上下黑边问题）。
    - 在其余候选中选择 **满足 `max(w, h) >= target_max_px` 的最小流**（典型命中 ~200 KB 的 `PreviewImage 1632×1088`），避免每次生成图标都解码 4500 万像素的全尺寸 `JpgFromRaw`，内存与耗时降低一个数量级。
  - **空格大图选流（`nef_select_for_preview`）**：
    - 始终选择像素面积最大的内嵌流（如 Z8/Z9 的 `8256×5504 JpgFromRaw`），确保 5K/6K 屏幕与双指捏合放大 100% 锐利。

### 3.2 零解码 / 零重编码 EXIF 方向与 ICC 色彩修补（`Core/nef_jpeg_patch.c`）

- **痛点**：尼康内嵌 `JpgFromRaw` 往往直接以 `FF D8 FF DB` 开头，既没有 APP1 EXIF 方向标签（竖拍横躺），也不携带 Adobe RGB ICC（色彩发灰）。
- **零重编码单次 `pread()` 拼接方案**：
  - **无 APP1（绝大多数机内 NEF）**：一次分配最终长度内存，直接写入 `FF D8` + 36 字节标准大端 EXIF APP1（仅含 `0x0112 Orientation`）+ 可选 APP2 `ICC_PROFILE` 分块（优先 NEF 内嵌 `0x8773` ICC，其次当 `ColorSpace == Adobe RGB` 时注入系统缓存的 `kCGColorSpaceAdobeRGB1998` ICC），随后单次 `pread()` 将剩余 JPEG 字节直读入后续内存。
  - **已有 APP1（如 NX Studio 编辑过的文件）**：扫描其 IFD0 的 `0x0112` 标签并**原位修改 2 字节**（兼容其自身 `II`/`MM` 字节序）；若 APP1 罕见地不含 `0x0112`，则替换为 36 字节标准 APP1。
  - 全程通过 `[NSData dataWithBytesNoCopy:buf length:len freeWhenDone:YES]` 零拷贝移交，**无任何像素解码或二次 JPEG 压缩损失**。

### 3.3 双 Quick Look 扩展实现方案

1. **访达缩略图扩展（`NEFThumbnailExtension.appex`）**：
   - `NSExtensionPointIdentifier`: `com.apple.quicklook.thumbnail`
   - `QLSupportsConcurrentRequests = true`：允许 `ThumbnailsAgent` 多核并发生成整目录缩略图。
   - **Retina 1x/2x/3x 满幅绘制（`NEFDrawImageFillingContext`）**：实测 macOS 传入 `QLThumbnailReply` `drawingBlock` 的 `CGBitmapContext` 在 2x Retina 屏上 CTM 为单位矩阵（1 unit = 1 pixel），因此统一使用 `CGBitmapContextGetWidth(ctx) / hypot(ctm.a, ctm.b)` 计算真实绘制矩形，杜绝左下角 1/4 缩略图缺陷。
   - **低内存硬约束**：`kCGImageSourceShouldCache = NO`，解码尺寸上限锁死 `<= 2048 px`，解码完毕立即释放 `jpegData`，并通过 `CFBridgingRelease` 将 `CGImageRef` 托管给 ARC，避免 Quick Look 取消请求时泄漏。
2. **空格大图预览扩展（`NEFPreviewExtension.appex`）**：
   - `NSExtensionPointIdentifier`: `com.apple.quicklook.preview`
   - `QLIsDataBasedPreview = true`：采用 **Data-Based Preview** 而非自定义 `NSViewController`。
   - 先用 `< 0.05 ms` 解析头信息计算旋转后的精确 `contentSize` 传给 `QLPreviewReply`，让系统按正确长宽比弹出原生窗口；随后在 `dataCreationBlock` 内返回 `UTTypeJPEG` 原始数据，直接由 macOS 原生 `QuickLookUIService` 硬件渲染，**100% 原生继承 Liquid Glass 窗口动效、双指缩放、Live Text、主体抠图、标记、旋转与分享**。
   - **兜底机制**：对极少数不含内嵌 JPEG 的特殊 NEF，自动回退到 macOS 原生 ImageIO（`NEFFallbackThumbnailFromImageIO` / `NEFFallbackJPEGDataFromImageIO`）。

### 3.4 macOS 15/26 冲突接管与权限路由方案

- **实测结论**：
  - `ThumbnailsAgent` 与 `QuickLookUIService` 会在后台长期缓存已拉起扩展的 XPC 句柄，仅执行 `qlmanage -r` 不会驱逐旧进程（如常驻占用高达 1.78 GB 内存的 `RawX Thumbnail`）。
  - macOS `QuickLookUI` 不允许两个启用中的第三方空格预览扩展对同一 UTI（`com.nikon.raw-image`）自定义排序，必须暂停冲突的 Camera RawX 空格预览。
- **标准接管流程**（封装在 `scripts/install.sh` 与宿主 App「① 接管 .NEF」按钮中）：
  1. `lsregister -f /Applications/NEFQuickLook.app`
  2. `pluginkit -e ignore` 暂停冲突的 `com.anogeissus.CameraRawX.RawThumbnail` 与 `RawQuickLook`（支持一键恢复）
  3. `pluginkit -a` + `pluginkit -e use` 注册并最后激活 `app.nefquicklook.thumbnail` 与 `app.nefquicklook.preview`
  4. 强制重启 `ThumbnailsAgent`、`QuickLookUIService` 及残留的 `RawX` 扩展进程，并执行 `qlmanage -r && qlmanage -r cache`

### 3.5 零磁盘残留与 24 小时常驻可靠性方案

- **零磁盘残留**：Core、Extensions 与 HostApp 全程无任何写盘临时文件或自定义磁盘缓存。
- **零泄漏与零死锁**：
  - 遥测采集弃用 `ps` 子进程管道，改用纯 C `<libproc.h>`（`proc_listallpids` / `proc_pidpath` / `proc_pidinfo`）+ Mach 内核 `host_statistics64(HOST_VM_INFO64)` + `sysctl("hw.memsize")`，耗时 `< 0.5 ms`。
  - `NEFRunCommand` 合并标准错误、先关闭写端、排空读端至 EOF、关闭读端 FD 后再 `waitUntilExit`，彻底杜绝 64 KB 管道死锁与 FD 泄漏。
  - 所有后台 GCD 队列与扩展回调均包裹独立 `@autoreleasepool`，并用 `atomic_bool _refreshInFlight` 防止定时刷新重叠堆积。
- **静默常驻与懒加载**：
  - `HostApp/Info.plist` 设置 `LSUIElement = true`，启动策略为 `NSApplicationActivationPolicyAccessory`。
  - 启动时不创建主窗口、不启动 3 秒刷新定时器，后台驻留 **CPU 0.0%**。
  - 点击右上角菜单栏图标打开仪表盘时才懒加载 `NSWindow` 并启动定时器；关闭窗口后立刻停表、清空拖拽区 `NSImage` 缓冲并切回 `Accessory` 模式。

---

## 4. UI 与视觉设计规范（Design System v1.4）

### 4.1 色彩体系（Apple Industrial × Geek Card 双主题，支持跟随系统自动切换）

彻底去除高饱和糖果配色与环境阴影，改用**明度阶梯 + 1pt 发丝线 + 单一电光蓝强调色**，并通过 `NSUserDefaults`（`NEFThemeMode`）持久化支持 **跟随系统（默认）/ 暗夜光学 Obsidian / 阳极浅灰 Titanium** 三模式实时切换：

| 语义角色 | Obsidian 暗夜光学 | Titanium 阳极浅灰 | 用途 |
| :--- | :--- | :--- | :--- |
| 画布底色 `canvasBg` | `#070A0F` | `#EEF2F7` | 主窗口底层画布 |
| 卡片对角渐变 `cardStart → End` | `#101621 → #0B0F17` | `#FFFFFF → #F7F9FC` | 135° 微弱渐变 Bento 卡片，零阴影 |
| 凹陷底 `recessedBg` | `#080C12` | `#EBF0F6` | KPI 读数框、EXIF 规格表、状态徽章、未选 Chip |
| 按钮面 `btnBg` / `btnBorder` | `#151E2C` / `#27354A` | `#E5ECF5` / `#CDD9E7` | 次级幽灵按钮、微按钮、菜单悬浮态 |
| 发丝线 `hairlineBorder` / `divider` | `#1F2B3D` / `#1A2434` | `#D4DEE9` / `#DCE4EE` | 1pt 卡片外框与内部分隔线 |
| 文字三级 `inkPrimary/Secondary/Muted` | `#F4F7FB` / `#94A3B8` / `#64748B` | `#0F172A` / `#475569` / `#64748B` | 主读数、正文与区块微标 |
| 唯一主强调色 `accent` | `#4D8EFF`（亮端 `#60A5FA`） | `#2563EB`（亮端 `#3B82F6`） | 主按钮「接管 .NEF」、内存刻度条、选中主题 Chip、开启态开关 |
| 中性次刻度 `barNeutral` | `#8A9BB2` | `#64748B` | 存储 24 段刻度条（克制不引入第二主题色） |
| 语义状态点 `ok / warn / err / idle` | `#22C55E / #F59E0B / #EF4444 / #64748B` | `#16A34A / #D97706 / #DC2626 / #94A3B8` | 6.5–7pt 纯净无发光实心状态点 |
| 硬件铭牌点缀 `nikonGold` | `#E5A93C` | `#C28410` | 仅用于顶栏 `HE★` 字符与 AppIcon 12 点钟镜头定位点 |

### 4.2 Bento 网格与悬浮设置菜单规范

- **窗口规格**：`760 × 556 pt`，透明标题栏（`NSWindowStyleMaskFullSizeContentView` + `titlebarAppearsTransparent = YES`），外边距 `18 pt`，卡片间距 `12 pt`，连续曲率圆角 `cornerRadius = 14 pt`（`kCACornerCurveContinuous`），**零投影**。
- **字体双轨**：中文与界面操作使用 `SF Pro / 苹方`；所有读数、毫秒耗时、分辨率、区块大写微标（`0.10em` 宽字距）统一使用 `SF Mono` 等宽字体（大数字 `-0.8` 负字距收紧）。
- **网格划分**：
  - **极简顶栏**（`y: 498..556`）：左侧 AppIcon + `NEFQuickLook` + `NIKON HE★ · v1.4` 凹陷铭牌；右侧仅保留 2 枚控件——主操作「接管 .NEF」与 28×28 矢量设置滑块图标按钮。
  - **第一排（3 卡等高 `162 pt`，`y: 322..484`）**：
    1. 左卡（`w: 233`）：**`MEMORY`**（`62%` 大号等宽主读数 + 顶部 `● NEF XX MB` 凹陷胶囊 + **24 段电光蓝精密硬件刻度条** + QL 服务/宿主内存页脚）。
    2. 中卡（`w: 234`）：**`STORAGE`**（`71%` + `剩 XXX GB` + 右上「清空缓存」微按钮 + **24 段中性钛灰刻度条** + QL 缓存与零磁盘残留页脚）。
    3. 右卡（`w: 233`）：**`EXTENSIONS`**（右上 `READY / CONFLICT / SETUP` 状态词 + 3 行发丝线清单：访达缩略图、空格大图预览、Camera RawX 及行内「暂停/恢复」微按钮）。
  - **第二排（2 卡等高 `292 pt`，`y: 18..310`）**：
    4. 左卡（`w: 228`）：**`WORKFLOW`**（`0.0% CPU` 徽章 + `01 / 02 / 03` 中性凹陷等宽序号清单 + 底部终端风单行状态回显条）。
    5. 右卡（`w: 484`）：**`INSPECTOR`**（左侧恒定 `#05070A` 暗房取景框 + 四角极细准星刻度；右侧 3 枚统一凹陷黑底 KPI 读数格 `PARSE / THUMB / DIRECT` + 6 行发丝线对齐 EXIF 规格表）。
- **动画悬浮设置二级菜单（`NEFSettingsOverlayView` + `NEFFloatingMenuCard`）**：
  - 点击右上角设置图标展开，锚定于按钮下方（`268 × 314 pt`），仅对顶栏下方工作区覆盖半透遮罩，点外部或按 `ESC` 即可收起。
  - 打开/关闭采用 `CoreAnimation` 平滑过渡（`180ms` cubic-bezier `(0.16, 1, 0.3, 1)` 淡入 + `0.96 → 1.0` 微缩 + `8pt` 下落；收起 `130ms` ease-in），并通过递增 `_menuAnimToken` 防止快速连点竞态。
  - 内含：**外观主题 3 段选择**（跟随系统 / 暗夜光学 / 阳极浅灰）、**开机静默自启**（带滑块过渡动画的 `NEFToggleSwitch`）、**系统设置 → 快速查看扩展**、**清空缓存并刷新访达**、**系统开机启动项设置…** 以及 **退出 NEFQuickLook**。

### 4.3 关键自绘控件与 AppIcon 规范

- **`NEFSegmentedMeterView`（24 段精密硬件刻度条）**：24 枚 `2pt` 圆角微柱等距排布，内存卡高亮电光蓝且末端亮蓝点睛，存储卡使用低饱和冷钛灰。
- **`NEFViewfinderView`（暗房取景器）**：无论主窗口处于暗夜还是浅灰主题，取景框内部始终维持 `#05070A` 纯暗房底，避免底色干扰摄影 RAW 曝光与色温判断。
- **AppIcon（`scripts/gen_icon.m`）**：
  - 阳极黑石墨渐变 Squircle 底板 + 顶部微光斜切内描边。
  - 四角极细蚀刻取景框准星 + 居中拉丝钛金属 Nikkor Z 卡口镜头环 + 深邃电光蓝/青色光学镀膜玻璃折射 + 12 点钟位置唯一一枚极克制的尼康暖金镜头定位点（`#E5A93C`），去除旧版多余斜角三角块与底部杂乱文字。
  - 直接写出标准 Apple `icns` 二进制容器（`icp4` 16px 至 `ic10` 1024px 共 10 档），零外部工具依赖。
- **右上角菜单栏图标（`NEFCreateStatusBarIcon`）**：
  - `18 × 18 pt` 矢量模板图（`image.template = YES`），绘制极简取景框四角 + 居中 Z 卡口圆环与核心光点，自适应 macOS 浅色/深色与 Liquid Glass 菜单栏。

---

## 5. 构建、签名与验证规范

```bash
# 编译通用二进制（arm64 + x86_64）并签名校验
make build

# 编译并运行全部 6 组自动化测试（含 30MB Z8 HE★ 基准与 500× 零泄漏压测）
make test

# 安装到 /Applications/NEFQuickLook.app、暂停 Camera RawX 并重启系统预览服务
make install

# 命令行单独检测/测速真实尼康 .NEF 文件
./build/nef-inspect /path/to/DSC_0001.NEF

# 干净卸载
make uninstall
```

- **签名顺序铁律**：必须严格 **由内向外、禁用 `--deep`** 进行签名：
  1. `NEFThumbnailExtension.appex`（附带 `Extensions/Common/Extension.entitlements`）
  2. `NEFPreviewExtension.appex`（附带 `Extensions/Common/Extension.entitlements`）
  3. `NEFQuickLook.app`（宿主应用本身不启用沙盒，以便调用 `pluginkit` / `qlmanage` / `libproc`）
- 如需对外分发，可通过环境变量传入证书：`SIGN_IDENTITY="Developer ID Application: ..." make build`。
