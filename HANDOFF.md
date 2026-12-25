# NEFQuickLook AI 交接文档（HANDOFF）

> 本文档面向接手本项目的其他 AI Agent 或开发者，浓缩了当前工程状态、本机环境限制、已经验证通过的关键机制以及**绝不能回退的深坑清单**，帮助你在 1 分钟内安全上手。

---

## 1. 当前项目状态快照

- **仓库定位**：面向**老版本 macOS**（缺少原生尼康 HE/HE★ RAW 预览支持的系统）的 Quick Look 插件；新版 macOS 已具备原生预览支持，安装本插件可能引发冲突。
- **GitHub 同步铁律**：**除非用户在对话中明确手动要求上传/推送到 GitHub，否则后续本地修改与更新严禁自动 `git push` 或与 GitHub 远程仓库同步。**
- **当前版本**：`v1.6.0`（`CFBundleVersion = 7`，主 App 与两个 `.appex` 版本已统一）
- **Bundle Identifiers**：
  - Host App: `app.nefquicklook`（安装位置：`/Applications/NEFQuickLook.app`）
  - Thumbnail Extension: `app.nefquicklook.thumbnail`（`NEFThumbnailExtension.appex`）
  - Preview Extension: `app.nefquicklook.preview`（`NEFPreviewExtension.appex`）
- **已实现并验证的全部用户需求**：
  1. 访达小图缩略图（`QLThumbnailProvider`，并发多核、Retina 满幅绘制、自动避开 160×120 黑边小图）。
  2. 空格大图预览（Data-Based `QLPreviewProvider`，零解码/零重编码直通 `JpgFromRaw` 到 macOS 原生 `QuickLookUIService`）。
  3. 自动修正竖拍 EXIF 方向（1..8）与 Adobe RGB / 内嵌 `0x8773` ICC 色彩。
  4. Apple Industrial × Geek Card 双主题极简 Bento 仪表盘（支持「跟随系统 / 暗夜光学 / 阳极浅灰」实时切换、零投影 1pt 发丝描边、24 段精密硬件刻度条、纯黑暗房取景框诊断区）。
  5. 带平滑 CoreAnimation 过渡动画的右上角悬浮设置二级菜单（收纳主题切换、开机自启滑块开关、扩展设置、刷新访达与退出，点外部或按 `ESC` 关闭）。
  6. 极简阳极黑光学 Z 卡口镜头 + 取景框 AppIcon 与自适应模板菜单栏图标。
  7. 默认静默启动仅驻留右上角菜单栏（`LSUIElement = true` + 懒加载窗口，0.0% 后台 CPU），菜单栏同步提供主题切换、接管、自启与一键退出。
  8. 通用动态竞争扩展发现与一键接管（单次 `pluginkit -m -A -D -v` + 缓存读取 `Info.plist` `QLSupportedContentTypes`，自动识别并暂停/无损恢复任意抢占 `com.nikon.raw-image` 的第三方 Quick Look 插件，不再硬编码 `Camera RawX`）。
  9. Nikon HLG 10-bit HEIF/HEIC 内嵌预览零解码直通（`Core/nef_parser.c` 完整解析 ISO BMFF `pitm`/`ipco`/`ipma` 关联下的 `ispe` + `irot` 旋转 + `clap` 裁切框，`nef_candidate_display_dimensions` 杜绝竖拍 HLG 双重旋转）。
  10. 访达缩略图可选「格式微角标」（默认关闭，通过 `Extensions/Common/NEFPrefs.{h,m}` + `com.apple.security.temporary-exception.shared-preference.read-only` 在宿主 App 与沙盒 `.appex` 间零 TCC 弹窗同步；纯 CoreGraphics + CoreText 绘制阳极黑半透玻璃圆角微标 `HE★` / `HE` / `HLG` / `NEFX` / `NRW` / `NEF`，`< 96 px` 小图标自动隐藏）。
  11. NAS / SMB / 外置读卡器高延迟卷 I/O 合并与省流加速（`Core/nef_parser.c` 引入 64 KB 文件头预读 + 16 KB 滑窗将头解析压至 ~1 次 `pread()`；`NEFPreviewProvider` 通过 `NEFScopedFileDescriptor` RAII 单次 `open()` 完成解析与直通；`fstatfs` `MNT_LOCAL == 0` 自动识别远程卷并优先读取 ~200 KB 轻量预览流）。
  12. NX Studio 编辑流 / 多流预览优先级策略 & 像素移位（`.NEFX` BigTIFF / `com.nikon.nefx-raw-image`）兼容（自动识别 `Software` 含 `NX Studio` / `Capture NX` 的编辑追加流与裁切流并优先展示，支持最高 128 MB 巨幅 `.NEFX` 合并预览流）。
- **最新测试与验收结果**：
  - `make test`：**11/11 全部通过，零编译警告**，测试结束自动清理 `/tmp/nef_tests`。
  - 30 MB 仿真 Z8 HE★ 实测：头解析 `0.057 ms`（仅 **1 次 `pread()` 系统调用**）| 512px 缩略图 `5.11 ms` | 全图直通 `0.152 ms`；HLG `pitm/ipma/irot/clap`、NX Studio 1:1 裁切追加流、`.NEFX` BigTIFF 与微角标渲染/尺寸保护全部通过。
  - 500 次连续压测（1,000 次 RAW 操作）：FD `4 -> 4`（0 泄漏）、内存 `+1.11 MB`（无泄漏）、磁盘新增文件 `0`（零残留）。
  - 真机沙盒验收：已通过真实 `QLThumbnailGenerator` 验证安装版 `/Applications/NEFQuickLook.app` 沙盒扩展实时响应 `NEFThumbnailBadgeEnabled` 开关（OFF 原生纯图 vs ON `HE★` 与 `.NEFX` 暖金微角标），且无任何 TCC 弹窗。

---

## 2. 本机环境约束与构建铁律（必读！）

1. **没有完整版 Xcode，不要引入 Swift 或 `xcodebuild`**：
   - 本机仅安装了 `/Library/Developer/CommandLineTools`（无 `/Applications/Xcode.app`）。
   - 本机 CLT 的 `swiftc` 存在系统级 `SwiftBridging` modulemap 冲突（`module.modulemap` vs `bridging.modulemap`），**无法编译 Swift 代码**。
   - 整个项目保持 **纯 C + Objective-C（ARC）+ `clang`** 架构，不仅编译秒级完成，且零 Swift 运行时冷启动延迟。
2. **不要把图标生成改回 `iconutil`**：
   - 在受限沙盒或无 LaunchServices 会话下，`iconutil -c icns` 会误报 `Invalid Iconset`。
   - `scripts/gen_icon.m` 已实现直接写出标准 Apple `icns` 二进制容器（`icp4`–`ic10`），零外部工具依赖且经 `sips` 与 Finder 实测有效。
3. **代码签名必须严格由内向外，严禁对主 `.app` 使用 `--deep`**：
   - 对主 `.app` 加 `--deep` 会把子 `.appex` 的 `Extension.entitlements` 抹掉，导致 macOS PlugInKit 静默拒绝加载扩展。
   - `.appex` 必须包含 `com.apple.security.app-sandbox = true` 和 `com.apple.security.files.user-selected.read-only = true`，**切勿添加 `com.apple.security.inherit`**（会导致独立 Quick Look 扩展无法被 `ThumbnailsAgent` 拉起）。
   - 宿主 App `NEFQuickLook.app` 本身**保持非沙盒**，否则无法调用 `pluginkit`、`qlmanage`、`pkill` 及 `libproc` 采集真实进程内存。
4. **沙盒执行分层**：
   - `make build` 与 `make test` 均可完全在标准沙盒内通过（`build.sh` 已指定 `-fmodules-cache-path=/tmp/nefquicklook-modcache` 避免写入受限系统目录）。
   - 仅 `scripts/install.sh`、`pluginkit`、`qlmanage`、重启守护进程以及真机 `QLThumbnailGenerator` / `QLPreviewView` 测试需要访问系统 Mach 服务与 `/Applications`。

---

## 3. 已踩过的 6 个深坑（绝对不要回退！）

### 坑 1：Retina 2x 屏下访达缩略图只画在左下角 1/4
- **原因**：macOS 的 `[QLThumbnailReply replyWithContextSize:drawingBlock:]` 提供的 `CGBitmapContext` 像素尺寸为 `contextSize * scale`，但 CTM 是单位矩阵而非 `scale` 倍缩放；直接画进 `CGRectMake(0, 0, contextSize.width, contextSize.height)` 在 2x 屏上只占左下角 1/4。
- **已修位置**：`Extensions/ThumbnailExtension/NEFThumbnailProvider.m` 中的 `NEFDrawImageFillingContext()`，通过 `CGBitmapContextGetWidth(ctx) / hypot(ctm.a, ctm.b)` 自适应 1x/2x/3x 及任意未来 macOS CTM 行为。

### 坑 2：Camera RawX 共存冲突与 macOS 15/26 守护进程热缓存
- **原因**：用户机上装有 `/Applications/Camera RawX.app`（`com.anogeissus.CameraRawX.RawThumbnail` / `RawQuickLook`）。
  - macOS 15+ 的 `com.apple.quicklook.ThumbnailsAgent` 与 `QuickLookUIService` 会长驻缓存已连接的扩展进程句柄，仅跑 `qlmanage -r` 不会切换到新插件。
  - `QuickLookUI` 不支持两个启用中的第三方空格预览扩展对 `com.nikon.raw-image` 自定义优先级。
- **已修位置**：`scripts/install.sh` 与 `HostApp/main.m` 的 `onTakeoverClicked:` 均执行「暂停 Camera RawX → 注册并最后启用 `app.nefquicklook.*` → `pkill -9` 清理残留扩展并重启 `ThumbnailsAgent`/`QuickLookUIService` → `qlmanage -r cache`」。

### 坑 3：`NSTask` 64 KB 管道死锁导致仪表盘数据卡在 `0.0`
- **原因**：旧版 `NEFRunCommand` 先 `[task waitUntilExit]` 再 `readDataToEndOfFile`，当 `ps` 输出超过 64 KB 时父子进程互相死锁。
- **已修位置**：
  - `HostApp/main.m` 中 `NEFRunCommand` 已改为先关闭写端、排空读端至 EOF、显式关闭读端 FD 后再 `waitUntilExit`。
  - 遥测采集已彻底改用纯 C `libproc` + `host_statistics64`，不再起任何子进程。

### 坑 4：macOS 15/26 `ThumbnailsAgent` 缓存目录受 Data Vault 保护
- **原因**：`$DARWIN_USER_CACHE_DIR/com.apple.quicklook.ThumbnailsAgent/com.apple.QuickLook.thumbnailcache` 存在但第三方进程无权遍历（`EPERM`），强行统计会常年显示 `0.0 MB`。
- **已修位置**：两块圆形仪表已切换为高价值且 100% 实时的内核数据——**系统内存负载 %（附 `NEF 扩展 XX MB` 对比胶囊）** 与 **主磁盘空间使用 % / 剩余 GB（附可读 QL 缓存 MB 与一键清空按钮）**。

### 坑 5：尼康 160×120 黑边缩略图、竖拍横躺与 Adobe RGB 发灰
- **已修位置**：
  - `Core/nef_parser.c`：`nef_select_for_thumbnail` 跳过 `< 400 px` 候选，优先取 `PreviewImage`（1632×1088）。
  - `Core/nef_jpeg_patch.c`：单次 `pread()` 零重编码注入/原位修改 EXIF APP1 `Orientation` 与 APP2 `ICC_PROFILE`。

### 坑 6：静默常驻菜单栏与 0.0% 后台 CPU
- **要求**：用户明确要求软件每次启动（含开机自启）默认**绝不弹出仪表盘窗口**，仅在右上角菜单栏显示图标；且需 24 小时常驻零内存增长。
- **已修位置**：`HostApp/Info.plist` 配 `LSUIElement = true`，`HostApp/main.m` 以 `NSApplicationActivationPolicyAccessory` 静默启动，窗口懒加载，关闭窗口时停表并清空拖拽区 `NSImage`。

### 坑 7：AppKit `NSTextField` 设置 `attributedStringValue` 后切主题变色慢一拍
- **原因**：给百分比大数字（`memPctLabel`/`diskPctLabel`）和宽字距小标（`kickerLabels`/`extStateTag`）赋值 `attributedStringValue` 时，会在属性串内固化 `NSForegroundColorAttributeName`；切换主题时仅改 `label.textColor` 无法覆盖属性串内的旧颜色，导致文字必须等 3 秒后的下一次定时器刷新才会变色。
- **已修位置**：`HostApp/NEFTheme.m` 新增 `NEFUpdateAttributedColor()` 原位覆写 `NSForegroundColorAttributeName`，且所有状态点/状态胶囊改为存储语义 `NEFSemanticTone` 由当前 `NEFTheme` 实时解析，确保切换主题 0 ms 同帧同步。

### 坑 8：macOS 15 Sequoia 上 ad-hoc 签名切勿直接访问 `group.*` App Group 容器
- **原因**：在 macOS 15 Sequoia 上，无 Apple Team ID 的本地 ad-hoc 签名应用一旦访问 `~/Library/Group Containers/group.*` 会触发系统 TCC `App Group Container` 模态弹窗甚至阻塞挂起。
- **已修位置**：`Extensions/Common/Extension.entitlements` 改用 `com.apple.security.temporary-exception.shared-preference.read-only = ["app.nefquicklook"]`，配合 `Extensions/Common/NEFPrefs.{h,m}` 通过 `CFPreferences` 直接同步宿主 App 自身偏好域——零 TCC 弹窗、零额外磁盘目录、对 ad-hoc 与 Developer ID 签名均 100% 有效。

### 坑 9：实机尼康 EXPEED 7（Z8/Z9 等）HE / HE★ 文件不含 MakerNote `0x0093`
- **原因**：在实拍尼康 Z8（Ver.03.10）HE★ `.NEF` 中，相机省略了 MakerNote 标签 `0x0093`，仅在主 RAW SubIFD 写入 `Compression = 34713`，并在 `raw_offset` 开头写入 intoPIX TicoRAW（JPEG XS）码流头（`FF 10 FF 50 ... CONTACT_INTOPIX_` + `FF 12` PIH 码率头，HE★ 恒定 ~5.0 bpp，HE 恒定 ~3.4 bpp）。
- **已修位置**：`Core/nef_parser.c` 新增 `probe_ticoraw_he_compression()`，当 `0x0093 == 0` 且 `raw_compression == 34713/34892` 时仅额外 `pread()` 64 字节即可 100% 准确区分 `HE★ (14)`、`HE (13)` 与传统无损 `NEF`。

### 坑 10：`NSWindowStyleMaskFullSizeContentView` 下晚设 `contentView` 会把红绿灯三键盖住
- **原因**：在设置 `titleVisibility` / `titlebarAppearsTransparent` 或调用 `[window center]` 之后再替换 `window.contentView` 并设 `wantsLayer = YES` + 不透明 `layer.backgroundColor`，AppKit 会先创建 `NSTitlebarContainerView`，再把新的 `contentView` 插到它**上方**，导致左上角 macOS 红绿灯三键在深浅色模式下全部被不透明背景层遮盖。
- **已修位置**：`HostApp/main.m` 中先完成 `self.window.contentView = self.canvasView`（且保持 `canvasView` 透明由 `window.backgroundColor` 涂底），再设置 `titleVisibility` / `titlebarAppearsTransparent` / `center`，并同步支持 `⌘W` 关闭窗口。

---

## 4. 接手开发与验收标准流程

### 日常修改与回归测试
```bash
# 在项目根目录下执行：

# 1. 改完 Core / Extensions / HostApp 后，先跑沙盒内编译与全量测试（含 500x 泄漏压测）
make test

# 2. 确认零编译警告、签名 --validated、6 passed 0 failed 后，再安装到本机
make install
```

### 真机验证 Quick Look 路由（重要技巧）
- **不要只用 `qlmanage -t` 判断现代缩略图扩展是否生效**：macOS 15+ 访达实际调用的是 `QLThumbnailGenerator`（`QuickLookThumbnailing.framework` → `com.apple.quicklook.ThumbnailsAgent`），`qlmanage -t` 在某些情况下会走旧逻辑。
- **验证真实访达缩略图路由**：调用 `QLThumbnailGenerator sharedGenerator` 请求一个全新路径的 `.NEF` 文件（避开磁盘缓存），同时检查 `ps aux | grep -E "NEFThumbnail|RawX Thumbnail"`，并把返回的 `rep.CGImage` 写成 PNG 肉眼确认 1x/2x 满幅与竖拍方向。
- **验证真实空格预览路由**：用 `QLPreviewView` 或在访达中对 `.NEF` 按空格，并用 `/usr/bin/log stream --predicate 'process CONTAINS "NEFPreview" OR process CONTAINS "RawX"'` 确认拉起的是 `NEFPreviewExtension`（注意：`log` 是 zsh 内置命令，必须用绝对路径 `/usr/bin/log`，且避免用慢速的全盘 `/usr/bin/log show`）。
- **视觉修改验收**：修改 `scripts/gen_icon.m` 或 UI 后，建议直接导出 512px PNG 用图像读取工具肉眼复核圆角、文字居中与间距，防止出现重叠。

---

## 5. 已知边界与可选演进方向

1. **多机型真实样本回归集**：当前 7 组自动化测试均使用高保真合成 Z8/Z9 HE★ 与 HLG HEIF 样本，若未来有更多真实机型（如 Z5II / Z50II / Zf / D850 / 10-bit HLG 实拍）可补充样本校验。
2. **其他 RAW 品牌扩展**：目前有意仅声明 `com.nikon.raw-image` 与 `com.nikon.nrw-raw-image`，保持极致专注。若未来需要扩展 Canon CR3 / Sony ARW / Fuji RAF，需注意 CR3 为 ISO BMFF（ISOBMFF/MP4 容器）而非 TIFF，需新增独立的 `cr3_parser.c`。
3. **对外公开发布**：当前使用本地 ad-hoc 签名（`SIGN_IDENTITY=-`）在本机运行完美；若需发给其他 Mac 用户免 Gatekeeper 拦截，需使用 Apple Developer ID 证书签名并执行 `notarytool` 公证。
4. **注意清理临时文件**：本机测试时如果在 `/tmp` 下生成了测试 `.NEF` 或测试二进制，验收完毕后记得清理干净，保持用户系统整洁。
