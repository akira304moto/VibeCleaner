# <img src="Resources/readme_icon.png" width="36" align="absmiddle" alt="VibeCleaner"> VibeCleaner

[English](README.md) | 中文

一款面向 macOS 的透明、可控、轻量级系统与应用缓存清理工具，同时提供 **原生 AppKit 图形界面应用（`VibeCleaner.app`）** 与 **零依赖 Bash 命令行脚本（`Tools/vibe-cleaner.sh`）**。无需安装完整 Xcode，仅需系统自带命令行工具即可编译运行。

## 核心特性

- **双形态覆盖**：
  - **GUI 版（`VibeCleaner.app`）**：左侧 6 大分类导航 + 右侧树形列表，支持逐级展开至二级子项精细勾选、按名称/标识/路径/体积排序、实时搜索过滤、在访达中定位、复制路径及后台并发体积统计。
  - **CLI 版（`Tools/vibe-cleaner.sh`）**：兼容 macOS 自带 Bash 3.2，默认以只读预览模式（dry-run）运行，支持按类别精确筛选与 `--sudo` 系统级清理。
- **自动识别应用归属**：通过 LaunchServices 与 `/Applications` 扫描，将 UUID 沙盒目录与 Bundle ID 还原为直观的应用名称与真实图标。
- **默认保守勾选与多重安全护栏**：
  - 扫描结果默认全部不勾选，由用户确认后自行勾选清理，避免误删。
  - GUI 版内置 `Cleaner.isSafe` 路径白名单，严格限制只允许清理 `~/Library/` 深层路径（≥ 3 级）、用户点目录（`~/.`）、`/var/folders/`（≥ 5 级）与 `/tmp/`（`/private/tmp/`）下的内容。
- **固定自签名证书**：构建脚本通过 `Tools/setup-signing.sh` 在独立钥匙串（`~/Library/Keychains/vibecleaner-signing.keychain-db`）中创建并复用 `VibeCleaner Local Signing` 证书（空密码、不弹窗、不修改系统登录钥匙串），重新编译后无需反复重新授权「完全磁盘访问权限」。

## GUI 版扫描与清理目录明细

### 1. 应用缓存

| 项目 | 扫描目录路径 | 说明 |
| :--- | :--- | :--- |
| **用户级应用缓存** | `~/Library/Caches/*` | 每个子目录独立列出；自动跳过系统同步关键目录 `CloudKit`、`com.apple.bird`、`com.apple.HomeKit`，并排除已归入「浏览器」分类的目录 |
| **App Group 缓存** | `~/Library/Group Containers/*/Library/Caches` | 汇总各 App Group 容器缓存（浏览器类自动归入「浏览器」分类） |
| **Electron / 桌面应用内置缓存** | `~/Library/Application Support/<App>/` 下的子目录：`Cache`、`Code Cache`、`GPUCache`、`DawnCache`、`GrShaderCache`、`ShaderCache`、`DawnWebGPUCache`、`DawnGraphiteCache`、`GraphiteDawnCache`、`CachedData`、`CachedExtensions`、`CachedExtensionVSIXs`、`CachedProfilesData`、`v8-compile-cache`、`Crashpad`、`Service Worker/CacheStorage`、`Service Worker/ScriptCache` | 自动遍历 `Application Support` 发现（跳过已在浏览器分类处理的目录），支持 VS Code、VS Code Insiders、Discord、Slack 等常见 Electron 应用 |
| **Adobe 媒体缓存** | `~/Library/Application Support/Adobe/Common/Media Cache Files`<br>`~/Library/Application Support/Adobe/Common/Media Cache`<br>`~/Library/Application Support/Adobe/Common/Peak Files` | 归入「应用内置缓存」条目下 |

### 2. 沙盒应用缓存

| 项目 | 扫描目录路径 | 说明 |
| :--- | :--- | :--- |
| **沙盒容器缓存** | `~/Library/Containers/*/Data/Library/Caches` | 读取容器元数据将 UUID 目录映射回对应应用名称与图标；浏览器容器（如 Safari）自动归入「浏览器」分类 |

### 3. 浏览器

同一浏览器分散在 `~/Library/Application Support/`、`~/Library/Caches/`、`~/Library/Containers/` 与 `~/Library/Group Containers/` 中的缓存会自动合并为一个条目：

| 浏览器 | 扫描目录路径 |
| :--- | :--- |
| **Safari / Safari Technology Preview** | `~/Library/Caches/com.apple.Safari*`<br>`~/Library/Containers/com.apple.Safari*/Data/Library/Caches`<br>`~/Library/Group Containers/*Safari*/Library/Caches` |
| **Chromium 系**<br>（Google Chrome / Beta / Canary、Chromium、Microsoft Edge、Brave、Vivaldi、Arc、Opera） | `~/Library/Application Support/<浏览器目录>/`（含根目录、`Default`、`Guest Profile` 及所有 `Profile *`）下的：`Cache`、`Code Cache`、`GPUCache`、`DawnCache`、`GrShaderCache`、`ShaderCache`、`GraphiteDawnCache`、`DawnWebGPUCache`、`DawnGraphiteCache`、`Service Worker/CacheStorage`、`Service Worker/ScriptCache`、`component_crx_cache`、`extensions_crx_cache`<br>以及磁盘缓存：`~/Library/Caches/<浏览器目录>`<br>具体 `<浏览器目录>` 包括：`Google/Chrome`、`Google/Chrome Beta`、`Google/Chrome Canary`、`Chromium`、`Microsoft Edge`、`BraveSoftware/Brave-Browser`、`Vivaldi`、`Arc/User Data`、`com.operasoftware.Opera` |
| **Firefox** | `~/Library/Application Support/Firefox/Profiles/*/` 下的：`cache2`、`startupCache`、`thumbnails`、`OfflineCache`、`jumpListCache`<br>以及 `~/Library/Caches/Firefox`、`~/Library/Caches/Mozilla` |

### 4. 窗口恢复状态

| 项目 | 扫描目录路径 | 说明 |
| :--- | :--- | :--- |
| **Saved Application State** | `~/Library/Saved Application State/*.savedState` | 按应用逐项列出窗口恢复状态目录 |

### 5. 临时文件

| 项目 | 扫描目录路径 |
| :--- | :--- |
| **诊断日志与崩溃报告** | `~/Library/Logs/*`<br>`~/Library/Application Support/CrashReporter/*` |
| **当前用户临时文件** | `DARWIN_USER_TEMP_DIR`（`/var/folders/.../T/`） |
| **当前用户临时缓存** | `DARWIN_USER_CACHE_DIR`（`/var/folders/.../C/`） |
| **系统共享临时文件** | `/private/tmp` |

### 6. 废纸篓

| 项目 | 扫描目录路径 |
| :--- | :--- |
| **废纸篓** | `~/.Trash` |

### 7. 深度缓存发现（Deep Scan）

除上述固定路径外，GUI 版还会深入遍历 `~/Library/Application Support/`、`~/Library/Containers/*/Data/` 与 `~/Library/Group Containers/`（最大深度 ≤ 10，不跟随符号链接），自动发现深层隐藏缓存：

- **直接命中的明确缓存目录名**：`CEFCache`、`v8-compile-cache`、`CachedData`、`CachedExtensions`、`CachedExtensionVSIXs`、`CachedProfilesData`、`Crashpad`、`BaimiaoImageCache`、`mapcache`、`_img_cache`。
- **需同级存在 Chromium 特征目录时才命中的缓存**：`Cache`、`Code Cache`、`GPUCache`、`DawnCache`、`GrShaderCache`、`ShaderCache`、`GraphiteDawnCache`、`DawnWebGPUCache`、`DawnGraphiteCache`（同级须含 `Local Storage`、`Cookies`、`Preferences`、`IndexedDB` 等标志项之一）；以及 `Service Worker` / `WebStorage` 下的 `CacheStorage` 与 `ScriptCache`。
- **按路径后缀命中**：`.../postbox/media/cache`、`.../qing/filecache`、`.../cef/cache`。
- **特定嵌套结构**：Safari 网页 App 嵌套容器 `.../Containers/<子容器>/Library/Caches`、微信 `.../xwechat_files/<账号>/cache`。
- **已确认应用名单**（其余新发现应用仅列出、默认不勾选）：微信、QQ、腾讯文档/小程序、百度网盘、WPS、网易云音乐、白描、Safari WebApp、Telegram、IT之家、彩云天气、阿里云盘、VS Code、Clidex、Codex、Apple Podcasts、`@deepseek-ai`。
- **严格剪枝保护目录（绝不进入）**：`db_storage`、`msg`、`business`、`WebsiteData`、`HTTPStorages`、`WebExtensions`、`AppExtensions`、`IndexedDB`、`Local Storage`、`Session Storage`、`Bottles`、`drive_c`、`node_modules`、`.git`、`Photos Library.photoslibrary`。

## CLI 版（`Tools/vibe-cleaner.sh`）类别与目录明细

### 默认类别（10 项）

| 类别 ID | 清理目录 / 执行命令 | 权限 |
| :--- | :--- | :--- |
| `user_caches` | `~/Library/Caches/*`（排除 `CloudKit`、`com.apple.bird`、`com.apple.HomeKit`）、`~/Library/Containers/*/Data/Library/Caches` | 普通用户 |
| `logs` | `~/Library/Logs/*`、`~/Library/Application Support/CrashReporter/*` | 普通用户 |
| `app_state` | `~/Library/Saved Application State/*` | 普通用户 |
| `browsers` | Safari/WebKit（`~/Library/Caches/com.apple.Safari`、`com.apple.WebKit.Networking`、`~/Library/Containers/com.apple.Safari/Data/Library/Caches`）、10 款 Chromium 系浏览器配置缓存与 `~/Library/Caches/<浏览器>`、Firefox `Profiles/*/{cache2,startupCache,thumbnails,OfflineCache,jumpListCache}` 与 `~/Library/Caches/{Firefox,Mozilla}` | 普通用户 |
| `apps` | `~/Library/Application Support/` 下 18 款常见 Electron/创作应用（VS Code、Cursor、VSCodium、Slack、Discord、Notion、Teams、Figma、Obsidian、Postman、Insomnia、Typora、Franz、Element、Signal、Spotify 等）的内置缓存子目录 + `Adobe/Common/{Media Cache Files,Media Cache,Peak Files}` | 普通用户 |
| `quicklook` | `qlmanage -r cache` 与 `${DARWIN_USER_CACHE_DIR}com.apple.QuickLook.thumbnailcache` | 普通用户 |
| `temp` | `DARWIN_USER_TEMP_DIR`（> 3 天）、`DARWIN_USER_CACHE_DIR`（> 7 天）、`/private/tmp`（> 7 天） | 普通用户 |
| `mail_dl` | `~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads/*` | 普通用户 |
| `dns` | `dscacheutil -flushcache`（加 `--sudo` 时同时执行 `killall -HUP mDNSResponder`） | 可选 `--sudo` |
| `system_caches` | `/Library/Caches/*`、`/Library/Logs/DiagnosticReports/*`、`/Library/Logs/*`、`/Library/Updates/*` | 需 `--sudo` |

### 可选类别（6 项，通过 `--all` 或 `--only` 启用）

| 类别 ID | 清理目录 / 执行命令 | 说明 |
| :--- | :--- | :--- |
| `trash` | `~/.Trash/*`、`/Volumes/*/.Trashes/<uid>/*` | 不可恢复 |
| `ios_updates` | `~/Library/iTunes/{iPhone,iPad,iPod} Software Updates/*` | 固件更新包 |
| `tm_snapshots` | `tmutil thinlocalsnapshots / 9999999999 4` | 需 `--sudo` |
| `font_cache` | `atsutil databases -remove` | 需 `--sudo`，重启或注销后生效 |
| `purge` | `purge` | 需 `--sudo`，释放可清除磁盘缓存 |
| `ios_backups` | `~/Library/Application Support/MobileSync/Backup` | **仅报告体积，绝不删除** |

## 系统要求与权限

- **操作系统**：macOS 12.0 或更高版本（GUI 版）；CLI 版支持所有现代 macOS
- **编译环境**：Xcode Command Line Tools（`xcode-select --install`）
- **完全磁盘访问权限（推荐）**：在 **系统设置 → 隐私与安全性 → 完全磁盘访问权限** 中授权 `VibeCleaner.app`（运行 CLI 时授权对应终端），以读取和清理沙盒容器与废纸篓目录。

## 构建与运行

### 图形界面版

```bash
./build.sh            # 增量编译（源码与资源未变更时跳过）
./build.sh --run      # 编译并直接启动 build/VibeCleaner.app
./build.sh --force    # 强制重新编译
./build.sh --icon     # 强制重新生成应用图标
./build.sh --clean    # 删除 build/ 目录
```

### 命令行版

```bash
./Tools/vibe-cleaner.sh                                # 预览默认类别可释放空间（不删除）
./Tools/vibe-cleaner.sh --clean                        # 交互确认后执行清理
./Tools/vibe-cleaner.sh --clean --sudo                 # 包含系统级缓存一并清理
./Tools/vibe-cleaner.sh --all -v                       # 预览全部 16 个类别并打印明细路径
./Tools/vibe-cleaner.sh --only browsers,logs --clean
./Tools/vibe-cleaner.sh --skip logs,temp --clean
./Tools/vibe-cleaner.sh --list                         # 查看所有支持的类别
```

## 项目结构

```text
VibeCleaner/
├── build.sh                  # 增量编译、图标生成、固定证书签名与打包脚本
├── README.md                 # 英文说明文档
├── README_ZH.md              # 中文说明文档
├── Sources/
│   ├── L10n.swift            # 本地化辅助
│   └── main.swift            # GUI 版核心源码（扫描器、深度发现、安全校验与 AppKit 界面）
├── Resources/
│   ├── Info.plist            # 应用包配置（最低系统 macOS 12.0，声明 en / zh-Hans）
│   ├── AppIcon.icns          # 应用图标
│   └── AppIcon.png           # 图标预览图
└── Tools/
    ├── vibe-cleaner.sh       # 命令行版 macOS 缓存清理脚本（兼容 Bash 3.2）
    ├── make-icon.swift       # 代码绘制生成 AppIcon.icns 与 AppIcon.png
    └── setup-signing.sh      # 独立钥匙串固定自签名证书创建脚本
```

## 开源协议

本项目采用 [GNU General Public License v3.0](LICENSE) 开源协议。

## 支持与赞助

如果这个项目对你有帮助，欢迎通过 [Buy Me a Coffee](https://buymeacoffee.com/akira304moto) 请作者喝杯咖啡。
