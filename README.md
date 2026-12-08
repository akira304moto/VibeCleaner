# <img src="Resources/readme_icon.png" width="36" align="absmiddle" alt="VibeCleaner"> VibeCleaner

English | [中文](README_ZH.md)

A transparent, controllable, lightweight system and app cache cleaner for macOS, offered as both a **native AppKit GUI app (`VibeCleaner.app`)** and a **zero-dependency Bash CLI script (`Tools/vibe-cleaner.sh`)**. Builds with Xcode Command Line Tools alone (no full Xcode required).

## Key Features

- **GUI + CLI Coverage**:
  - **GUI (`VibeCleaner.app`)**: 6 top-level categories on the left + expandable tree view on the right (drilling down two levels for granular selection), sorting by name/identifier/path/size, live search filtering, Reveal in Finder, Copy Path, and concurrent background size calculation.
  - **CLI (`Tools/vibe-cleaner.sh`)**: Compatible with macOS's built-in Bash 3.2, runs in read-only dry-run mode by default, supports category filtering (`--only` / `--skip`), and optional `--sudo` system-level cleanup.
- **App Resolution**: Uses LaunchServices and `/Applications` scanning to resolve sandbox UUID folders and bundle IDs into human-readable app names and real app icons.
- **Conservative Defaults & Safety Guardrails**:
  - All scanned items start unchecked so nothing is deleted without explicit user selection.
  - Built-in `Cleaner.isSafe` path allowlist restricts deletions strictly to deep `~/Library/` paths (≥ 3 components), user dot-directories (`~/.`), `/var/folders/` (≥ 5 components), and `/tmp/` (`/private/tmp/`).
- **Persistent Local Signing Certificate**: `Tools/setup-signing.sh` creates and reuses a `VibeCleaner Local Signing` certificate in a dedicated keychain (`~/Library/Keychains/vibecleaner-signing.keychain-db`) without touching your login keychain, so macOS Full Disk Access permission persists across rebuilds.

## GUI Categories & Scanned Paths

### 1. App Caches

| Item | Scanned Paths | Notes |
| :--- | :--- | :--- |
| **User App Caches** | `~/Library/Caches/*` | Lists each subfolder separately; skips system sync directories (`CloudKit`, `com.apple.bird`, `com.apple.HomeKit`) and browser caches handled under Browsers |
| **App Group Caches** | `~/Library/Group Containers/*/Library/Caches` | Groups App Group container caches (browser groups go under Browsers) |
| **App Built-in Caches (Electron / Desktop)** | Subfolders under `~/Library/Application Support/<App>/`: `Cache`, `Code Cache`, `GPUCache`, `DawnCache`, `GrShaderCache`, `ShaderCache`, `DawnWebGPUCache`, `DawnGraphiteCache`, `GraphiteDawnCache`, `CachedData`, `CachedExtensions`, `CachedExtensionVSIXs`, `CachedProfilesData`, `v8-compile-cache`, `Crashpad`, `Service Worker/CacheStorage`, `Service Worker/ScriptCache` | Auto-discovered across `Application Support` (skipping browser folders), covering VS Code, VS Code Insiders, Discord, Slack, and other Electron apps |
| **Adobe Media Cache** | `~/Library/Application Support/Adobe/Common/Media Cache Files`, `Media Cache`, `Peak Files` | Grouped under App Built-in Caches |

### 2. Sandboxed App Caches

| Item | Scanned Paths | Notes |
| :--- | :--- | :--- |
| **Container Caches** | `~/Library/Containers/*/Data/Library/Caches` | Reads container metadata to map UUID folders back to app names and icons; browser containers (e.g. Safari) go under Browsers |

### 3. Browsers

Caches for the same browser across `Application Support`, `Caches`, `Containers`, and `Group Containers` are merged into one entry:

| Browser | Scanned Paths |
| :--- | :--- |
| **Safari / Safari Technology Preview** | `~/Library/Caches/com.apple.Safari*`, `~/Library/Containers/com.apple.Safari*/Data/Library/Caches`, `~/Library/Group Containers/*Safari*/Library/Caches` |
| **Chromium-Based** (Google Chrome / Beta / Canary, Chromium, Microsoft Edge, Brave, Vivaldi, Arc, Opera) | `Cache`, `Code Cache`, `GPUCache`, `DawnCache`, `GrShaderCache`, `ShaderCache`, `GraphiteDawnCache`, `DawnWebGPUCache`, `DawnGraphiteCache`, `Service Worker/CacheStorage`, `Service Worker/ScriptCache`, `component_crx_cache`, `extensions_crx_cache` under root / `Default` / `Guest Profile` / `Profile *` in `~/Library/Application Support/<Browser>/`, plus disk cache in `~/Library/Caches/<Browser>` |
| **Firefox** | `cache2`, `startupCache`, `thumbnails`, `OfflineCache`, `jumpListCache` under `~/Library/Application Support/Firefox/Profiles/*/`, plus `~/Library/Caches/Firefox` and `~/Library/Caches/Mozilla` |

### 4. Saved Window States

| Item | Scanned Paths | Notes |
| :--- | :--- | :--- |
| **Saved Application State** | `~/Library/Saved Application State/*.savedState` | Listed per application |

### 5. Temporary Files

| Item | Scanned Paths |
| :--- | :--- |
| **Diagnostic Logs & Crash Reports** | `~/Library/Logs/*`, `~/Library/Application Support/CrashReporter/*` |
| **Current User Temp Files & Cache** | `DARWIN_USER_TEMP_DIR` (`/var/folders/.../T/`), `DARWIN_USER_CACHE_DIR` (`/var/folders/.../C/`) |
| **System Shared Temp Files** | `/private/tmp` |

### 6. Trash

| Item | Scanned Paths |
| :--- | :--- |
| **Trash** | `~/.Trash` |

### 7. Deep Cache Discovery

In addition to fixed paths, the GUI traverses `~/Library/Application Support/`, `~/Library/Containers/*/Data/`, and `~/Library/Group Containers/` (max depth 10, never following symlinks):

- **Explicit cache names**: `CEFCache`, `v8-compile-cache`, `CachedData`, `CachedExtensions`, `CachedExtensionVSIXs`, `CachedProfilesData`, `Crashpad`, `BaimiaoImageCache`, `mapcache`, `_img_cache`.
- **Chromium-sibling caches**: `Cache`, `Code Cache`, `GPUCache`, `DawnCache`, `GrShaderCache`, `ShaderCache`, `GraphiteDawnCache`, `DawnWebGPUCache`, `DawnGraphiteCache` (only when paired with sibling Chromium markers like `Local Storage`, `Cookies`, `Preferences`, `IndexedDB`), plus `CacheStorage` / `ScriptCache` under `Service Worker` / `WebStorage`.
- **Path suffixes & nested structures**: `.../postbox/media/cache`, `.../qing/filecache`, `.../cef/cache`, Safari Web App nested containers (`.../Containers/<subcontainer>/Library/Caches`), and WeChat (`.../xwechat_files/<account>/cache`).
- **Protected pruned folders (never entered)**: `db_storage`, `msg`, `business`, `WebsiteData`, `HTTPStorages`, `WebExtensions`, `AppExtensions`, `IndexedDB`, `Local Storage`, `Session Storage`, `Bottles`, `drive_c`, `node_modules`, `.git`, `Photos Library.photoslibrary`.

## CLI (`Tools/vibe-cleaner.sh`) Categories

### Default Categories (10)

| Category ID | Targets / Commands | Privileges |
| :--- | :--- | :--- |
| `user_caches` | `~/Library/Caches/*` (excluding `CloudKit`, `com.apple.bird`, `com.apple.HomeKit`), `~/Library/Containers/*/Data/Library/Caches` | User |
| `logs` | `~/Library/Logs/*`, `~/Library/Application Support/CrashReporter/*` | User |
| `app_state` | `~/Library/Saved Application State/*` | User |
| `browsers` | Safari/WebKit, 10 Chromium-based browsers, and Firefox caches | User |
| `apps` | Built-in caches for 18 Electron/creative apps in `~/Library/Application Support/` + Adobe media caches | User |
| `quicklook` | `qlmanage -r cache` & QuickLook thumbnail cache | User |
| `temp` | `DARWIN_USER_TEMP_DIR` (> 3 days), `DARWIN_USER_CACHE_DIR` (> 7 days), `/private/tmp` (> 7 days) | User |
| `mail_dl` | `~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads/*` | User |
| `dns` | `dscacheutil -flushcache` (+ `killall -HUP mDNSResponder` with `--sudo`) | Optional `--sudo` |
| `system_caches` | `/Library/Caches/*`, `/Library/Logs/DiagnosticReports/*`, `/Library/Logs/*`, `/Library/Updates/*` | Requires `--sudo` |

### Optional Categories (6, via `--all` or `--only`)

| Category ID | Targets / Commands | Notes |
| :--- | :--- | :--- |
| `trash` | `~/.Trash/*`, `/Volumes/*/.Trashes/<uid>/*` | Irreversible |
| `ios_updates` | `~/Library/iTunes/{iPhone,iPad,iPod} Software Updates/*` | Firmware update packages |
| `tm_snapshots` | `tmutil thinlocalsnapshots / 9999999999 4` | Requires `--sudo` |
| `font_cache` | `atsutil databases -remove` | Requires `--sudo`; takes effect after logout/reboot |
| `purge` | `purge` | Requires `--sudo`; frees purgeable disk cache |
| `ios_backups` | `~/Library/Application Support/MobileSync/Backup` | **Report size only; never deleted** |

## Requirements & Permissions

- **Operating System**: macOS 12.0 or later (GUI); CLI supports all modern macOS versions
- **Build Tools**: Xcode Command Line Tools (`xcode-select --install`)
- **Full Disk Access (Recommended)**: Grant `VibeCleaner.app` (or your terminal for CLI) access in **System Settings → Privacy & Security → Full Disk Access** to inspect and clean sandboxed containers and Trash.

## Build & Usage

### GUI App

```bash
./build.sh            # Incremental build (skips if sources/resources unchanged)
./build.sh --run      # Build and launch build/VibeCleaner.app
./build.sh --force    # Force full rebuild
./build.sh --icon     # Regenerate app icon
./build.sh --clean    # Remove build/ directory
```

### CLI Script

```bash
./Tools/vibe-cleaner.sh                                # Dry-run preview of default categories
./Tools/vibe-cleaner.sh --clean                        # Interactive confirmation before cleaning
./Tools/vibe-cleaner.sh --clean --sudo                 # Include system-level caches
./Tools/vibe-cleaner.sh --all -v                       # Preview all 16 categories with detailed paths
./Tools/vibe-cleaner.sh --only browsers,logs --clean
./Tools/vibe-cleaner.sh --skip logs,temp --clean
./Tools/vibe-cleaner.sh --list                         # List all supported categories
```

## Project Structure

```text
VibeCleaner/
├── build.sh                  # Incremental build, icon generation, local signing & bundling
├── README.md                 # English documentation
├── README_ZH.md              # Chinese documentation
├── Sources/
│   ├── L10n.swift            # Localization helper
│   └── main.swift            # Core GUI source (scanner, deep discovery, safety checks & AppKit UI)
├── Resources/
│   ├── Info.plist            # Bundle config (macOS 12.0+, en / zh-Hans)
│   ├── AppIcon.icns          # App icon
│   └── AppIcon.png           # Icon preview
└── Tools/
    ├── vibe-cleaner.sh       # Bash 3.2-compatible macOS cache cleaning CLI
    ├── make-icon.swift       # CoreGraphics icon generator
    └── setup-signing.sh      # Dedicated keychain local signing certificate setup
```

## License

This project is licensed under the [GNU General Public License v3.0](LICENSE).

## Support

If you find this project helpful, feel free to support development on [Buy Me a Coffee](https://buymeacoffee.com/akira304moto).
