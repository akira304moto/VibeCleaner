# <img src="Resources/readme_icon.png" width="36" align="absmiddle" alt="VibeCleaner"> VibeCleaner

English | [中文](README_ZH.md)

A transparent, controllable, lightweight system and app cache cleaner for macOS, built as a **native AppKit GUI app (`VibeCleaner.app`)**. Builds with Xcode Command Line Tools alone (no full Xcode required).

## Key Features

- **Comprehensive, Granular Scanning**:
  - 8 top-level categories on the left + expandable tree view on the right (lazy-loading up to 8 levels deep so you can drill directly into nested directories like `CloudKit/com.apple.bird/.../ClonedFiles` and select individual folders or files).
  - App Group caches, Electron/desktop built-in caches, and `/Library/Caches/*` are listed per app so the biggest space consumers surface immediately when sorted by size.
  - Sorting by name/path/size, live search filtering, Reveal in Finder, Copy Path, and concurrent background size calculation.
- **APFS Clone-Aware Sizing**:
  - Uses `getattrlist` (`ATTR_CMNEXT_PRIVATESIZE`, `ATTR_CMNEXT_CLONEID`, `ATTR_CMNEXT_CLONE_REFCNT`) to deduplicate APFS copy-on-write clones and report **realistic reclaimable physical space** aligned with Finder's available disk space.
  - When a folder contains significant shared clones, the Location column and tooltips also show the logical size (`w/ clones`) for full transparency.
- **App Resolution**: Uses LaunchServices and `/Applications` scanning to resolve sandbox UUID folders and bundle IDs into human-readable app names and real app icons.
- **Conservative Defaults & Safety Guardrails**:
  - All scanned items start unchecked so nothing is deleted without explicit user selection.
  - Read-only reporting for sensitive items like iOS Device Backups (visible and inspectable in Finder, never deletable from the app).
  - Built-in path allowlists (`Cleaner.isSafe` / `Cleaner.isSafeSystem`) strictly restrict user deletions to deep `~/Library/` paths (≥ 3 components), user dot-directories (`~/.`), `/var/folders/` (≥ 5 components), `/tmp/` (`/private/tmp/`), and current-user external volume trashes (`/Volumes/*/.Trashes/<uid>`); system-level deletions are restricted to `/Library/{Caches,Logs,Updates}` and request macOS administrator privileges only when system items are selected.
- **Persistent Local Signing Certificate**: `Tools/setup-signing.sh` creates and reuses a `VibeCleaner Local Signing` certificate in a dedicated keychain (`~/Library/Keychains/vibecleaner-signing.keychain-db`) without touching your login keychain, so macOS Full Disk Access permission persists across rebuilds.

## Scanned Categories & Paths

### 1. App Caches

| Item | Scanned Paths | Notes |
| :--- | :--- | :--- |
| **User App Caches** | `~/Library/Caches/*` | Lists every subfolder separately (including `CloudKit`, `com.apple.bird`, `com.apple.HomeKit`); browser & WebKit caches are routed under Browsers |
| **App Group Caches** | `~/Library/Group Containers/*/Library/Caches` | Listed per app (browser groups are merged under Browsers) |
| **App Built-in Caches (Electron / Desktop)** | Subfolders under `~/Library/Application Support/<App>/`: `Cache`, `Code Cache`, `GPUCache`, `DawnCache`, `GrShaderCache`, `ShaderCache`, `DawnWebGPUCache`, `DawnGraphiteCache`, `GraphiteDawnCache`, `CachedData`, `CachedExtensions`, `CachedExtensionVSIXs`, `CachedProfilesData`, `v8-compile-cache`, `Crashpad`, `logs`, `Service Worker/CacheStorage`, `Service Worker/ScriptCache` | Auto-discovered and listed per app across `Application Support` (skipping browser folders) |
| **Adobe Media Cache** | `~/Library/Application Support/Adobe/Common/{Media Cache Files,Media Cache,Peak Files}` | Dedicated entry |
| **GoogleUpdater Update Cache** | `~/Library/Application Support/Google/GoogleUpdater/crx_cache` | Dedicated entry |
| **QuickLook Thumbnail Cache** | `${DARWIN_USER_CACHE_DIR}com.apple.QuickLook.thumbnailcache` | Excluded from `DARWIN_USER_CACHE_DIR` to avoid double-counting; runs `qlmanage -r cache` after cleaning |

### 2. Sandboxed App Caches

| Item | Scanned Paths | Notes |
| :--- | :--- | :--- |
| **Container Caches** | `~/Library/Containers/*/Data/Library/Caches` | Maps container metadata back to app names and icons; browser containers (e.g. Safari) go under Browsers |
| **Mail Attachment Cache** | `~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads` | Listed separately under Sandboxed App Caches |

### 3. Browsers

Caches for the same browser across `Application Support`, `Caches`, `Containers`, and `Group Containers` are merged into one entry:

| Browser | Scanned Paths |
| :--- | :--- |
| **Safari / Safari Technology Preview / WebKit** | `~/Library/Caches/com.apple.Safari*`, `~/Library/Caches/com.apple.WebKit*`, `~/Library/Containers/com.apple.Safari*/Data/Library/Caches`, `~/Library/Group Containers/*Safari*/Library/Caches` |
| **Chromium-Based** (Google Chrome / Beta / Canary, Chromium, Microsoft Edge, Brave, Vivaldi, Arc, Opera) | `Cache`, `Code Cache`, `GPUCache`, `DawnCache`, `GrShaderCache`, `ShaderCache`, `GraphiteDawnCache`, `DawnWebGPUCache`, `DawnGraphiteCache`, `Service Worker/CacheStorage`, `Service Worker/ScriptCache`, `component_crx_cache`, `extensions_crx_cache` under root / `Default` / `Guest Profile` / `Profile *` in `~/Library/Application Support/<Browser>/` (covering both `com.operasoftware.Opera` and `Opera Software/Opera Stable`), plus disk cache in `~/Library/Caches/<Browser>` |
| **Firefox** | `cache2`, `startupCache`, `thumbnails`, `OfflineCache`, `jumpListCache` under `~/Library/Application Support/Firefox/Profiles/*/`, plus `~/Library/Caches/Firefox` and `~/Library/Caches/Mozilla` |

### 4. Saved Window States

| Item | Scanned Paths | Notes |
| :--- | :--- | :--- |
| **Saved Application State** | `~/Library/Saved Application State/*.savedState` | Listed per application |

### 5. Temporary Files

All temporary folders clear contents directly (no age cutoff):

| Item | Scanned Paths |
| :--- | :--- |
| **Logs & Crash Reports** | `~/Library/Logs/*`, `~/Library/Application Support/CrashReporter/*` |
| **App Temp Files** | `DARWIN_USER_TEMP_DIR` (`/var/folders/.../T/`) |
| **Runtime Caches** | `DARWIN_USER_CACHE_DIR` (`/var/folders/.../C/`, excluding QuickLook cache) |
| **`/tmp` Files** | `/private/tmp` |

### 6. Devices & Backups

| Item | Scanned Paths | Notes |
| :--- | :--- | :--- |
| **iOS / iPadOS Software Updates** | `~/Library/iTunes/{iPhone,iPad,iPod} Software Updates` | Deletable firmware update packages |
| **iOS Device Backups (Read-only)** | `~/Library/Application Support/MobileSync/Backup` | **Report size only; never deleted** (double-click to reveal in Finder) |

### 7. System Caches (Admin on Clean)

Scanned read-only without prompting; triggers a single native macOS administrator authorization dialog only when system items are checked for cleaning:

| Item | Scanned Paths / Commands | Notes |
| :--- | :--- | :--- |
| **System App Caches** | `/Library/Caches/*` | Listed per subfolder |
| **System Logs & Diagnostic Reports** | `/Library/Logs/*` | Expandable per log folder/file |
| **System Update Cache** | `/Library/Updates` | Cleans contents |
| **Time Machine Local Snapshots** | `tmutil listlocalsnapshots /` | Displays snapshot count; cleans via `tmutil thinlocalsnapshots / 9999999999 4` |

### 8. Trash

| Item | Scanned Paths | Notes |
| :--- | :--- | :--- |
| **User Trash** | `~/.Trash` | |
| **External Volume Trash** | `/Volumes/<Volume>/.Trashes/<uid>` | Mounted external volumes only |

### Deep Cache Discovery

In addition to fixed paths, VibeCleaner traverses `~/Library/Application Support/`, `~/Library/Containers/*/Data/`, and `~/Library/Group Containers/` (max depth 10, never following symlinks):

- **Explicit cache names**: `CEFCache`, `v8-compile-cache`, `CachedData`, `CachedExtensions`, `CachedExtensionVSIXs`, `CachedProfilesData`, `Crashpad`, `BaimiaoImageCache`, `mapcache`, `_img_cache`, `crx_cache`, `UpdateCache`, `update_cache`, `UpdaterCache`, `PendingUpdates`.
- **Chromium-sibling caches**: `Cache`, `Code Cache`, `GPUCache`, `DawnCache`, `GrShaderCache`, `ShaderCache`, `GraphiteDawnCache`, `DawnWebGPUCache`, `DawnGraphiteCache` (only when paired with sibling Chromium markers like `Local Storage`, `Cookies`, `Preferences`, `IndexedDB`), plus `CacheStorage` / `ScriptCache` under `Service Worker` / `WebStorage`.
- **Path suffixes & nested structures**: `.../postbox/media/cache`, `.../qing/filecache`, `.../cef/cache`, `.../updates/downloadsessions`, `.../updates/cache`, `.../updater/pending`, Safari Web App nested containers (`.../Containers/<subcontainer>/Library/Caches`), and WeChat (`.../xwechat_files/<account>/cache`).
- **Protected pruned folders (never entered)**: `db_storage`, `msg`, `business`, `WebsiteData`, `HTTPStorages`, `WebExtensions`, `AppExtensions`, `IndexedDB`, `Local Storage`, `Session Storage`, `Bottles`, `drive_c`, `node_modules`, `.git`, `Photos Library.photoslibrary`.

## Requirements & Permissions

- **Operating System**: macOS 12.0 or later
- **Build Tools**: Xcode Command Line Tools (`xcode-select --install`)
- **Full Disk Access (Recommended)**: Grant `VibeCleaner.app` access in **System Settings → Privacy & Security → Full Disk Access** to inspect and clean sandboxed containers and Trash.

## Build & Usage

```bash
./build.sh                # Incremental build (skips if sources/resources unchanged)
./build.sh --install      # Build and install directly to /Applications/VibeCleaner.app (avoids iCloud xattr pollution)
./build.sh --install --run # Build, install to /Applications, and launch
./build.sh --run          # Build and launch build/VibeCleaner.app
./build.sh --force        # Force full rebuild
./build.sh --icon         # Regenerate app icon
./build.sh --clean        # Remove build/ directory
```

## Project Structure

```text
VibeCleaner/
├── build.sh                  # Incremental build, icon generation, local signing & bundling
├── README.md                 # English documentation
├── README_ZH.md              # Chinese documentation
├── Sources/
│   ├── L10n.swift            # Localization helper
│   └── main.swift            # Core GUI source (scanner, APFS sizing, deep discovery, safety checks & AppKit UI)
├── Resources/
│   ├── Info.plist            # Bundle config (macOS 12.0+, en / zh-Hans)
│   ├── AppIcon.icns          # App icon
│   └── AppIcon.png           # Icon preview
└── Tools/
    ├── make-icon.swift       # CoreGraphics icon generator
    └── setup-signing.sh      # Dedicated keychain local signing certificate setup
```

## License

This project is licensed under the [GNU General Public License v3.0](LICENSE).

## Support

If you find this project helpful, feel free to support development on [Buy Me a Coffee](https://buymeacoffee.com/akira304moto).
