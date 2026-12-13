# <img src="Resources/readme_icon.png" width="36" align="absmiddle" alt="VibeCleaner"> VibeCleaner

[English](README.md) | 中文

一款面向 macOS 的透明、可控、轻量级系统与应用缓存清理工具，采用 **原生 AppKit 图形界面（`VibeCleaner.app`）** 构建。无需安装完整 Xcode，仅需系统自带命令行工具即可编译运行。

## 核心特性

- **全面且精细的扫描视图**：
  - 左侧 8 大分类导航 + 右侧树形列表，支持按需懒加载展开至最多 8 层子目录（可直接钻进 `CloudKit/com.apple.bird/.../ClonedFiles` 等深层目录定位大文件并精细勾选）。
  - App Group 缓存、Electron / 桌面应用内置缓存、`/Library/Caches/*` 均按应用拆分独立列项，按体积排序一眼就能看到真正的大头。
  - 支持按名称/路径/体积排序、实时搜索过滤、在访达中定位、复制路径及后台并发体积统计。
- **APFS 克隆去重体积统计**：
  - 通过 `getattrlist`（`ATTR_CMNEXT_PRIVATESIZE`、`ATTR_CMNEXT_CLONEID`、`ATTR_CMNEXT_CLONE_REFCNT`）识别 APFS 写时复制克隆体，主体积展示**预计可真实释放的物理空间**（与访达“可用空间”变化口径一致）。
  - 当目录内存在大量共享克隆体时，位置列与悬浮提示会额外标注逻辑总体积（`含克隆 …`），兼顾准确与透明。
- **自动识别应用归属**：通过 LaunchServices 与 `/Applications` 扫描，将 UUID 沙盒目录与 Bundle ID 还原为直观的应用名称与真实图标。
- **默认保守勾选与多重安全护栏**：
  - 扫描结果默认全部不勾选，由用户确认后自行勾选清理；敏感目录（如 iOS 设备备份）仅报告体积、禁止删除。
  - 内置路径白名单（`Cleaner.isSafe` / `Cleaner.isSafeSystem`）：用户级仅允许清理 `~/Library/` 深层路径（≥ 3 级）、用户点目录（`~/.`）、`/var/folders/`（≥ 5 级）、`/tmp/`（`/private/tmp/`）以及当前用户外接卷废纸篓（`/Volumes/*/.Trashes/<uid>`）；系统级仅限 `/Library/{Caches,Logs,Updates}` 及本地快照，且仅在勾选系统级项目清理时弹窗请求一次管理员权限。
- **固定自签名证书**：构建脚本通过 `Tools/setup-signing.sh` 在独立钥匙串（`~/Library/Keychains/vibecleaner-signing.keychain-db`）中创建并复用 `VibeCleaner Local Signing` 证书（空密码、不弹窗、不修改系统登录钥匙串），重新编译后无需反复重新授权「完全磁盘访问权限」。

## 扫描与清理目录明细

### 1. 应用缓存

| 项目 | 扫描目录路径 | 说明 |
| :--- | :--- | :--- |
| **用户级应用缓存** | `~/Library/Caches/*` | 全部子目录独立列出（含 `CloudKit`、`com.apple.bird`、`com.apple.HomeKit`）；浏览器与 WebKit 缓存自动归入「浏览器」分类 |
| **App Group 缓存** | `~/Library/Group Containers/*/Library/Caches` | 按应用拆分独立列出（浏览器类归入「浏览器」分类） |
| **Electron / 桌面应用内置缓存** | `~/Library/Application Support/<App>/` 下的子目录：`Cache`、`Code Cache`、`GPUCache`、`DawnCache`、`GrShaderCache`、`ShaderCache`、`DawnWebGPUCache`、`DawnGraphiteCache`、`GraphiteDawnCache`、`CachedData`、`CachedExtensions`、`CachedExtensionVSIXs`、`CachedProfilesData`、`v8-compile-cache`、`Crashpad`、`logs`、`Service Worker/CacheStorage`、`Service Worker/ScriptCache` | 自动遍历 `Application Support` 发现并按应用拆分列出（跳过浏览器目录） |
| **Adobe 媒体缓存** | `~/Library/Application Support/Adobe/Common/{Media Cache Files,Media Cache,Peak Files}` | 独立列项 |
| **GoogleUpdater 更新缓存** | `~/Library/Application Support/Google/GoogleUpdater/crx_cache` | 独立列项 |
| **QuickLook 缩略图缓存** | `${DARWIN_USER_CACHE_DIR}com.apple.QuickLook.thumbnailcache` | 已从「运行时缓存」中剔除防重复统计，清理后自动执行 `qlmanage -r cache` |

### 2. 沙盒应用缓存

| 项目 | 扫描目录路径 | 说明 |
| :--- | :--- | :--- |
| **沙盒容器缓存** | `~/Library/Containers/*/Data/Library/Caches` | 读取容器元数据将 UUID 目录映射回对应应用名称与图标；浏览器容器（如 Safari）自动归入「浏览器」分类 |
| **邮件附件缓存** | `~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads` | 独立列项 |

### 3. 浏览器

同一浏览器分散在 `~/Library/Application Support/`、`~/Library/Caches/`、`~/Library/Containers/` 与 `~/Library/Group Containers/` 中的缓存会自动合并为一个条目：

| 浏览器 | 扫描目录路径 |
| :--- | :--- |
| **Safari / Safari Technology Preview / WebKit** | `~/Library/Caches/com.apple.Safari*`<br>`~/Library/Caches/com.apple.WebKit*`<br>`~/Library/Containers/com.apple.Safari*/Data/Library/Caches`<br>`~/Library/Group Containers/*Safari*/Library/Caches` |
| **Chromium 系**<br>（Google Chrome / Beta / Canary、Chromium、Microsoft Edge、Brave、Vivaldi、Arc、Opera） | `~/Library/Application Support/<浏览器目录>/`（含根目录、`Default`、`Guest Profile` 及所有 `Profile *`）下的：`Cache`、`Code Cache`、`GPUCache`、`DawnCache`、`GrShaderCache`、`ShaderCache`、`GraphiteDawnCache`、`DawnWebGPUCache`、`DawnGraphiteCache`、`Service Worker/CacheStorage`、`Service Worker/ScriptCache`、`component_crx_cache`、`extensions_crx_cache`<br>以及磁盘缓存：`~/Library/Caches/<浏览器目录>`<br>具体 `<浏览器目录>` 包括：`Google/Chrome`、`Google/Chrome Beta`、`Google/Chrome Canary`、`Chromium`、`Microsoft Edge`、`BraveSoftware/Brave-Browser`、`Vivaldi`、`Arc/User Data`、`com.operasoftware.Opera`、`Opera Software/Opera Stable` |
| **Firefox** | `~/Library/Application Support/Firefox/Profiles/*/` 下的：`cache2`、`startupCache`、`thumbnails`、`OfflineCache`、`jumpListCache`<br>以及 `~/Library/Caches/Firefox`、`~/Library/Caches/Mozilla` |

### 4. 窗口恢复状态

| 项目 | 扫描目录路径 | 说明 |
| :--- | :--- | :--- |
| **Saved Application State** | `~/Library/Saved Application State/*.savedState` | 按应用逐项列出窗口恢复状态目录 |

### 5. 临时文件

所有临时目录均直接清空内容（不设时间限制）：

| 项目 | 扫描目录路径 |
| :--- | :--- |
| **日志与崩溃报告** | `~/Library/Logs/*`<br>`~/Library/Application Support/CrashReporter/*` |
| **应用临时文件** | `DARWIN_USER_TEMP_DIR`（`/var/folders/.../T/`） |
| **运行时缓存** | `DARWIN_USER_CACHE_DIR`（`/var/folders/.../C/`，已排除 QuickLook 缩略图缓存） |
| **`/tmp` 临时文件** | `/private/tmp` |

### 6. 设备与备份

| 项目 | 扫描目录路径 | 说明 |
| :--- | :--- | :--- |
| **iOS / iPadOS 固件更新包** | `~/Library/iTunes/{iPhone,iPad,iPod} Software Updates` | 可勾选清理的固件更新包 |
| **iOS 设备备份（仅查看）** | `~/Library/Application Support/MobileSync/Backup` | **仅报告体积，禁止删除**（双击可在访达中定位） |

### 7. 系统缓存（清理时需管理员权限）

扫描阶段只读展示无需密码；仅在勾选系统级条目并点击清理时触发一次系统原生管理员授权弹窗：

| 项目 | 扫描目录 / 执行命令 | 说明 |
| :--- | :--- | :--- |
| **系统应用缓存** | `/Library/Caches/*` | 按子目录逐项列出 |
| **系统诊断日志** | `/Library/Logs/*` | 可展开查看各日志子项 |
| **系统更新缓存** | `/Library/Updates` | 清空目录内容 |
| **时间机器本地快照** | `tmutil listlocalsnapshots /` | 显示本地快照数量，清理时执行 `tmutil thinlocalsnapshots / 9999999999 4` |

### 8. 废纸篓

| 项目 | 扫描目录路径 | 说明 |
| :--- | :--- | :--- |
| **废纸篓** | `~/.Trash` | 当前用户废纸篓 |
| **外接磁盘废纸篓** | `/Volumes/<卷名>/.Trashes/<uid>` | 仅扫描已挂载的外接卷 |

### 深度缓存发现（Deep Scan）

除上述固定路径外，还会深入遍历 `~/Library/Application Support/`、`~/Library/Containers/*/Data/` 与 `~/Library/Group Containers/`（最大深度 ≤ 10，不跟随符号链接），自动发现深层隐藏缓存：

- **直接命中的明确缓存目录名**：`CEFCache`、`v8-compile-cache`、`CachedData`、`CachedExtensions`、`CachedExtensionVSIXs`、`CachedProfilesData`、`Crashpad`、`BaimiaoImageCache`、`mapcache`、`_img_cache`、`crx_cache`、`UpdateCache`、`update_cache`、`UpdaterCache`、`PendingUpdates`。
- **需同级存在 Chromium 特征目录时才命中的缓存**：`Cache`、`Code Cache`、`GPUCache`、`DawnCache`、`GrShaderCache`、`ShaderCache`、`GraphiteDawnCache`、`DawnWebGPUCache`、`DawnGraphiteCache`（同级须含 `Local Storage`、`Cookies`、`Preferences`、`IndexedDB` 等标志项之一）；以及 `Service Worker` / `WebStorage` 下的 `CacheStorage` 与 `ScriptCache`。
- **按路径后缀命中**：`.../postbox/media/cache`、`.../qing/filecache`、`.../cef/cache`、`.../updates/downloadsessions`、`.../updates/cache`、`.../updater/pending`。
- **特定嵌套结构**：Safari 网页 App 嵌套容器 `.../Containers/<子容器>/Library/Caches`、微信 `.../xwechat_files/<账号>/cache`。
- **已确认应用名单**（其余新发现应用仅列出、默认不勾选）：微信、QQ、腾讯文档/小程序、百度网盘、WPS、网易云音乐、白描、Safari WebApp、Telegram、IT之家、彩云天气、阿里云盘、VS Code、Clidex、Codex、Apple Podcasts、`@deepseek-ai`。
- **严格剪枝保护目录（绝不进入）**：`db_storage`、`msg`、`business`、`WebsiteData`、`HTTPStorages`、`WebExtensions`、`AppExtensions`、`IndexedDB`、`Local Storage`、`Session Storage`、`Bottles`、`drive_c`、`node_modules`、`.git`、`Photos Library.photoslibrary`。

## 系统要求与权限

- **操作系统**：macOS 12.0 或更高版本
- **编译环境**：Xcode Command Line Tools（`xcode-select --install`）
- **完全磁盘访问权限（推荐）**：在 **系统设置 → 隐私与安全性 → 完全磁盘访问权限** 中授权 `VibeCleaner.app`，以读取和清理沙盒容器与废纸篓目录。

## 构建与运行

```bash
./build.sh                # 增量编译（源码与资源未变更时跳过）
./build.sh --install      # 编译并直接安装到 /Applications/VibeCleaner.app（绕开 iCloud 扩展属性污染）
./build.sh --install --run # 编译、安装到 /Applications 并启动
./build.sh --run          # 编译并直接启动 build/VibeCleaner.app
./build.sh --force        # 强制重新编译
./build.sh --icon         # 强制重新生成应用图标
./build.sh --clean        # 删除 build/ 目录
```

## 项目结构

```text
VibeCleaner/
├── build.sh                  # 增量编译、图标生成、固定证书签名与打包脚本
├── README.md                 # 英文说明文档
├── README_ZH.md              # 中文说明文档
├── Sources/
│   ├── L10n.swift            # 本地化辅助
│   └── main.swift            # GUI 核心源码（扫描器、APFS 体积统计、深度发现、安全校验与 AppKit 界面）
├── Resources/
│   ├── Info.plist            # 应用包配置（最低系统 macOS 12.0，声明 en / zh-Hans）
│   ├── AppIcon.icns          # 应用图标
│   └── AppIcon.png           # 图标预览图
└── Tools/
    ├── make-icon.swift       # 代码绘制生成 AppIcon.icns 与 AppIcon.png
    └── setup-signing.sh      # 独立钥匙串固定自签名证书创建脚本
```

## 开源协议

本项目采用 [GNU General Public License v3.0](LICENSE) 开源协议。

## 支持与赞助

如果这个项目对你有帮助，欢迎通过 [Buy Me a Coffee](https://buymeacoffee.com/akira304moto) 请作者喝杯咖啡。
