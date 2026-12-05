#!/bin/bash
# ============================================================================
# vibe-cleaner.sh — macOS 缓存清理工具
# 只依赖系统自带命令，无需 Xcode（装了命令行工具即可，甚至不装也行）。
# 兼容 macOS 自带的 bash 3.2。
#
# 默认只"预览"（dry-run），不会删除任何东西；加 --clean 才会真正清理。
#
# 用法:
#   ./vibe-cleaner.sh                    预览默认类别能释放多少空间
#   ./vibe-cleaner.sh --clean            真正清理（会先让你确认）
#   ./vibe-cleaner.sh --clean --sudo     连同系统级缓存一起清理（需要管理员密码）
#   ./vibe-cleaner.sh --all -v           预览所有类别（含可选类别），显示每个路径
#   ./vibe-cleaner.sh --only browsers,logs --clean
#   ./vibe-cleaner.sh --skip logs,temp --clean
#   ./vibe-cleaner.sh --list             列出所有类别
# ============================================================================

VERSION="1.0.0"

MODE="dry"        # dry | clean
ASSUME_YES=0
USE_SUDO=0
ALL=0
VERBOSE=0
ONLY=""
SKIP=""
SUDO=""           # 全局提权前缀（--sudo 后为 "sudo"）
S=""              # 当前类别使用的前缀（系统级类别才会用到 $SUDO）
CAT_KB=0
TOTAL_KB=0
FAILS=0
SEEN=()
KEEPALIVE_PID=""

shopt -s nullglob

if [ -t 1 ]; then
  B=$'\033[1m'; G=$'\033[32m'; Y=$'\033[33m'; R=$'\033[31m'; D=$'\033[2m'; N=$'\033[0m'
else
  B=""; G=""; Y=""; R=""; D=""; N=""
fi

DEFAULT_CATS="user_caches logs app_state browsers apps quicklook temp mail_dl dns system_caches"
OPT_CATS="trash ios_updates tm_snapshots font_cache purge ios_backups"

# ------------------------------------------------------------------ 类别说明
cat_desc() {
  case "$1" in
    user_caches)   echo "用户缓存：~/Library/Caches 及各沙盒应用(Containers)缓存";;
    logs)          echo "日志与崩溃报告：~/Library/Logs、CrashReporter、DiagnosticReports";;
    app_state)     echo "应用窗口恢复状态：Saved Application State";;
    browsers)      echo "浏览器缓存：Safari/Chrome/Edge/Brave/Arc/Vivaldi/Opera/Firefox";;
    apps)          echo "Electron/创作类应用缓存：VS Code、Cursor、Slack、Discord、Notion、Adobe 媒体缓存等";;
    quicklook)     echo "QuickLook 预览与缩略图缓存";;
    temp)          echo "临时文件：临时目录/缓存目录中超过 3~7 天未改动的文件";;
    mail_dl)       echo "邮件附件下载缓存（Mail Downloads）";;
    dns)           echo "刷新 DNS 缓存";;
    system_caches) echo "系统级缓存：/Library/Caches、/Library/Logs、/Library/Updates  [需 --sudo]";;
    trash)         echo "清空废纸篓  [可选，不可恢复]";;
    ios_updates)   echo "iPhone/iPad 固件更新包（~/Library/iTunes）  [可选]";;
    tm_snapshots)  echo "时间机器本地快照  [可选，需 --sudo]";;
    font_cache)    echo "字体缓存重建  [可选，需 --sudo，需重启/注销生效]";;
    purge)         echo "释放内存中的可清除磁盘缓存 (purge)  [可选，需 --sudo]";;
    ios_backups)   echo "iOS 设备备份：仅报告大小，不会删除  [仅报告]";;
    *)             echo "";;
  esac
}

needs_sudo() {
  case "$1" in system_caches|tm_snapshots|font_cache|purge) return 0;; esac
  return 1
}

# ------------------------------------------------------------------ 工具函数
human() {
  awk -v k="$1" 'BEGIN{ split("KB MB GB TB",u," "); i=1; while(k>=1024 && i<4){k/=1024;i++} if(i==1) printf "%d %s",k,u[i]; else printf "%.1f %s",k,u[i] }'
}

size_kb() { $S du -sk "$1" 2>/dev/null | awk '{s+=$1} END{print s+0}'; }

short_path() {
  case "$1" in
    "$HOME"/*) printf '~%s' "${1#"$HOME"}";;
    *) printf '%s' "$1";;
  esac
}

vprint() {  # kb path
  [ "$VERBOSE" = 1 ] || return 0
  [ "$1" -gt 0 ] || return 0
  printf "      %s%10s%s  %s\n" "$D" "$(human "$1")" "$N" "$(short_path "$2")"
}

is_safe_path() {
  case "$1" in
    ""|"/"|"$HOME"|"$HOME/"|"/Users"|"/Users/"|"/Library"|"/Applications"|"/private"|"/private/var"|"/var"|"/tmp"|"/System"*|"/usr"*|"/bin"*|"/sbin"*) return 1;;
  esac
  [ ${#1} -ge 10 ] || return 1
  return 0
}

is_seen() {
  local s
  for s in "${SEEN[@]}"; do
    [ "$1" = "$s" ] && return 0
    case "$1" in "$s"/*) return 0;; esac
  done
  return 1
}

# 清空目录内容（保留目录本身）；若是文件则删除文件。可传多个路径/通配结果。
clean_paths() {
  local p kb after
  for p in "$@"; do
    [ -e "$p" ] || [ -L "$p" ] || continue
    is_safe_path "$p" || continue
    is_seen "$p" && continue
    SEEN+=("$p")
    kb=$(size_kb "$p")
    [ "$kb" -gt 0 ] || continue
    if [ "$MODE" = clean ]; then
      if [ -d "$p" ] && [ ! -L "$p" ]; then
        $S find "$p" -mindepth 1 -maxdepth 1 -exec rm -rf {} + >/dev/null 2>&1 || FAILS=$((FAILS+1))
      else
        $S rm -f "$p" >/dev/null 2>&1 || FAILS=$((FAILS+1))
      fi
      if [ -e "$p" ]; then after=$(size_kb "$p"); else after=0; fi
      kb=$((kb-after)); [ "$kb" -lt 0 ] && kb=0
    fi
    CAT_KB=$((CAT_KB+kb))
    vprint "$kb" "$p"
  done
}

# 只清理目录中 N 天未改动的普通文件
clean_old() {  # dir days
  local d="$1" days="$2" bytes kb
  [ -n "$d" ] && [ -d "$d" ] || return 0
  is_safe_path "$d" || return 0
  is_seen "$d" && return 0
  SEEN+=("$d")
  bytes=$($S find "$d" -type f -mtime +"$days" -exec stat -f %z {} + 2>/dev/null | awk '{s+=$1} END{print s+0}')
  kb=$((bytes/1024))
  [ "$kb" -gt 0 ] || return 0
  if [ "$MODE" = clean ]; then
    $S find "$d" -type f -mtime +"$days" -delete >/dev/null 2>&1 || FAILS=$((FAILS+1))
  fi
  CAT_KB=$((CAT_KB+kb))
  vprint "$kb" "$d (>${days}天)"
}

# 调用外部工具清理；measure_path 用来估算释放量（可为空）
tool_clean() {  # measure_path cmd args...
  local mp="$1" kb=0 after=0
  shift
  command -v "$1" >/dev/null 2>&1 || return 0
  if [ -n "$mp" ] && [ -e "$mp" ] && ! is_seen "$mp"; then
    kb=$(size_kb "$mp")
    SEEN+=("$mp")
  fi
  if [ "$MODE" = clean ]; then
    $S "$@" >/dev/null 2>&1 || FAILS=$((FAILS+1))
    if [ "$kb" -gt 0 ]; then
      if [ -e "$mp" ]; then after=$(size_kb "$mp"); fi
      kb=$((kb-after)); [ "$kb" -lt 0 ] && kb=0
    fi
  else
    [ "$VERBOSE" = 1 ] && printf "      %s将执行: %s%s\n" "$D" "$*" "$N"
  fi
  CAT_KB=$((CAT_KB+kb))
  [ -n "$mp" ] && vprint "$kb" "$mp"
}

# ------------------------------------------------------------------ 各类别
c_user_caches() {
  local p
  for p in "$HOME/Library/Caches/"*; do
    case "${p##*/}" in CloudKit|com.apple.bird|com.apple.HomeKit) continue;; esac
    clean_paths "$p"
  done
  # 沙盒应用（含微信、QQ、钉钉、Safari 等）缓存目录
  for p in "$HOME/Library/Containers/"*"/Data/Library/Caches"; do
    clean_paths "$p"
  done
}

c_logs() {
  clean_paths "$HOME/Library/Logs/"*
  clean_paths "$HOME/Library/Application Support/CrashReporter/"*
}

c_app_state() {
  clean_paths "$HOME/Library/Saved Application State/"*
}

c_browsers() {
  local base prof sub name
  # Safari / WebKit
  clean_paths "$HOME/Library/Caches/com.apple.Safari" "$HOME/Library/Caches/com.apple.WebKit.Networking" \
              "$HOME/Library/Containers/com.apple.Safari/Data/Library/Caches"

  # Chromium 系
  for name in "Google/Chrome" "Google/Chrome Beta" "Google/Chrome Canary" "Chromium" \
              "Microsoft Edge" "BraveSoftware/Brave-Browser" "Vivaldi" "Arc/User Data" \
              "com.operasoftware.Opera" "Opera Software/Opera Stable"; do
    base="$HOME/Library/Application Support/$name"
    [ -d "$base" ] || continue
    for prof in "$base" "$base/Default" "$base/Guest Profile" "$base/Profile "*; do
      [ -d "$prof" ] || continue
      for sub in "Cache" "Code Cache" "GPUCache" "DawnCache" "GrShaderCache" "ShaderCache" \
                 "GraphiteDawnCache" "Service Worker/CacheStorage" "Service Worker/ScriptCache"; do
        clean_paths "$prof/$sub"
      done
    done
    clean_paths "$HOME/Library/Caches/$name"
  done

  # Firefox
  clean_paths "$HOME/Library/Caches/Firefox" "$HOME/Library/Caches/Mozilla"
  for prof in "$HOME/Library/Application Support/Firefox/Profiles/"*; do
    for sub in cache2 startupCache thumbnails OfflineCache jumpListCache; do
      clean_paths "$prof/$sub"
    done
  done
}

c_apps() {
  local app base sub
  for app in "Code" "Code - Insiders" "Cursor" "VSCodium" "Slack" "discord" "Notion" \
             "Microsoft Teams" "Microsoft Teams (work or school)" "Figma" "obsidian" \
             "Postman" "Insomnia" "Typora" "Franz" "Element" "Signal" "Spotify"; do
    base="$HOME/Library/Application Support/$app"
    [ -d "$base" ] || continue
    for sub in "Cache" "Code Cache" "GPUCache" "DawnCache" "GrShaderCache" "ShaderCache" \
               "CachedData" "CachedExtensions" "CachedExtensionVSIXs" "CachedProfilesData" \
               "Service Worker/CacheStorage" "Service Worker/ScriptCache" "logs" "Crashpad/completed"; do
      clean_paths "$base/$sub"
    done
  done
  # Adobe 媒体缓存
  clean_paths "$HOME/Library/Application Support/Adobe/Common/Media Cache Files" \
              "$HOME/Library/Application Support/Adobe/Common/Media Cache" \
              "$HOME/Library/Application Support/Adobe/Common/Peak Files"
}


c_quicklook() {
  local uc
  tool_clean "" qlmanage -r cache
  uc=$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)
  [ -n "$uc" ] && clean_paths "${uc}com.apple.QuickLook.thumbnailcache"
}

c_temp() {
  clean_old "$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)" 3
  clean_old "$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)" 7
  clean_old "/private/tmp" 7
}

c_mail_dl() {
  clean_paths "$HOME/Library/Containers/com.apple.mail/Data/Library/Mail Downloads/"*
}

c_dns() {
  if [ "$MODE" = clean ]; then
    dscacheutil -flushcache >/dev/null 2>&1
    if [ -n "$SUDO" ] || [ "$(id -u)" -eq 0 ]; then
      $SUDO killall -HUP mDNSResponder >/dev/null 2>&1
    else
      printf "      %s提示: 未提权，仅刷新了 dscacheutil；加 --sudo 可彻底刷新 mDNSResponder%s\n" "$Y" "$N"
    fi
  elif [ "$VERBOSE" = 1 ]; then
    printf "      %s将执行: dscacheutil -flushcache; killall -HUP mDNSResponder%s\n" "$D" "$N"
  fi
}

c_system_caches() {
  clean_paths "/Library/Caches/"*
  clean_paths "/Library/Logs/DiagnosticReports/"* "/Library/Logs/"*
  clean_paths "/Library/Updates/"*
}

c_trash() {
  clean_paths "$HOME/.Trash/"*
  local v
  for v in /Volumes/*/.Trashes/"$(id -u)"; do clean_paths "$v/"*; done
}

c_ios_updates() {
  clean_paths "$HOME/Library/iTunes/iPhone Software Updates/"* \
              "$HOME/Library/iTunes/iPad Software Updates/"* \
              "$HOME/Library/iTunes/iPod Software Updates/"*
}

c_tm_snapshots() {
  local n
  n=$(tmutil listlocalsnapshots / 2>/dev/null | grep -c 'com.apple')
  printf "      %s本地快照数量: %s%s\n" "$D" "$n" "$N"
  [ "$n" -gt 0 ] || return 0
  if [ "$MODE" = clean ]; then
    $S tmutil thinlocalsnapshots / 9999999999 4 >/dev/null 2>&1 || FAILS=$((FAILS+1))
  fi
}

c_font_cache() {
  if [ "$MODE" = clean ]; then
    $S atsutil databases -remove >/dev/null 2>&1 || FAILS=$((FAILS+1))
    printf "      %s字体缓存已删除，请重启或注销后生效%s\n" "$Y" "$N"
  elif [ "$VERBOSE" = 1 ]; then
    printf "      %s将执行: sudo atsutil databases -remove%s\n" "$D" "$N"
  fi
}

c_purge() {
  if [ "$MODE" = clean ]; then
    $S purge >/dev/null 2>&1 || FAILS=$((FAILS+1))
  elif [ "$VERBOSE" = 1 ]; then
    printf "      %s将执行: sudo purge%s\n" "$D" "$N"
  fi
}

c_ios_backups() {  # 仅报告
  local d="$HOME/Library/Application Support/MobileSync/Backup" kb
  [ -d "$d" ] || return 0
  kb=$(size_kb "$d")
  printf "      %s设备备份占用 %s，位于 %s ——请在 Finder 中手动管理%s\n" "$Y" "$(human "$kb")" "$(short_path "$d")" "$N"
}

# ------------------------------------------------------------------ 流程
usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; }

list_cats() {
  local id tag
  echo "${B}默认类别${N}"
  for id in $DEFAULT_CATS; do printf "  %-14s %s\n" "$id" "$(cat_desc "$id")"; done
  echo
  echo "${B}可选类别（--all 或 --only 指定）${N}"
  for id in $OPT_CATS; do printf "  %-14s %s\n" "$id" "$(cat_desc "$id")"; done
}

valid_cat() {
  local id
  for id in $DEFAULT_CATS $OPT_CATS; do [ "$id" = "$1" ] && return 0; done
  return 1
}

run_cat() {
  local id="$1" tag=""
  CAT_KB=0
  S=""
  if needs_sudo "$id"; then
    if [ -z "$SUDO" ] && [ "$(id -u)" -ne 0 ]; then
      printf "  %10s  %-14s %s\n" "跳过" "$id" "需要管理员权限，请加 --sudo"
      return
    fi
    S="$SUDO"
  fi
  "c_$id"
  if [ "$id" != "ios_backups" ]; then
    TOTAL_KB=$((TOTAL_KB+CAT_KB))
  fi
  if [ "$id" = "ios_backups" ]; then
    printf "  %10s  %-14s %s\n" "-" "$id" "$(cat_desc "$id")"
  elif [ "$CAT_KB" -gt 0 ]; then
    printf "  %s%10s%s  %-14s %s\n" "$G" "$(human "$CAT_KB")" "$N" "$id" "$(cat_desc "$id")"
  else
    printf "  %s%10s  %-14s %s%s\n" "$D" "0" "$id" "$(cat_desc "$id")" "$N"
  fi
}

cleanup_exit() {
  [ -n "$KEEPALIVE_PID" ] && kill "$KEEPALIVE_PID" 2>/dev/null
}
trap cleanup_exit EXIT

# ---- 参数
while [ $# -gt 0 ]; do
  case "$1" in
    -c|--clean)   MODE="clean";;
    -n|--dry-run) MODE="dry";;
    -y|--yes)     ASSUME_YES=1;;
    -s|--sudo)    USE_SUDO=1;;
    -a|--all)     ALL=1;;
    -v|--verbose) VERBOSE=1;;
    -l|--list)    list_cats; exit 0;;
    --only)       shift; ONLY=",$1,";;
    --skip)       shift; SKIP=",$1,";;
    -h|--help)    usage; exit 0;;
    --version)    echo "vibe-cleaner $VERSION"; exit 0;;
    *) echo "未知参数: $1"; usage; exit 1;;
  esac
  shift
done

if [ "$(uname)" != "Darwin" ]; then
  echo "${R}这个脚本只能在 macOS 上运行。${N}"; exit 1
fi

# 以 sudo 直接运行脚本时，HOME 可能指向 root，修正为原用户
if [ "$(id -u)" -eq 0 ] && [ -n "$SUDO_USER" ]; then
  HOME=$(dscl . -read "/Users/$SUDO_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}')
  USER="$SUDO_USER"
fi
[ -d "$HOME" ] || { echo "无法确定用户主目录"; exit 1; }

# ---- 选择类别
SELECTED=""
if [ -n "$ONLY" ]; then
  for id in $(echo "$ONLY" | tr ',' ' '); do
    valid_cat "$id" || { echo "${R}未知类别: $id（用 --list 查看）${N}"; exit 1; }
    SELECTED="$SELECTED $id"
  done
else
  CANDIDATES="$DEFAULT_CATS"
  [ "$ALL" = 1 ] && CANDIDATES="$DEFAULT_CATS $OPT_CATS"
  for id in $CANDIDATES; do
    case "$SKIP" in *",$id,"*) continue;; esac
    SELECTED="$SELECTED $id"
  done
fi

# ---- 提权
if [ "$USE_SUDO" = 1 ] && [ "$(id -u)" -ne 0 ]; then
  echo "需要管理员权限以清理系统级缓存……"
  sudo -v || { echo "提权失败"; exit 1; }
  SUDO="sudo"
  ( while kill -0 "$$" 2>/dev/null; do sudo -n true 2>/dev/null; sleep 40; done ) &
  KEEPALIVE_PID=$!
fi

# ---- 确认
if [ "$MODE" = clean ] && [ "$ASSUME_YES" != 1 ]; then
  echo "${B}将真正删除以下类别的缓存：${N}"
  for id in $SELECTED; do printf "  - %-14s %s\n" "$id" "$(cat_desc "$id")"; done
  echo
  echo "${Y}建议先退出浏览器和正在使用的应用，以便缓存能被完整清理。${N}"
  printf "继续？[y/N] "
  read -r ans </dev/tty
  case "$ans" in y|Y|yes|YES) ;; *) echo "已取消"; exit 0;; esac
fi

# ---- 执行
BEFORE_FREE=$(df -k / | awk 'NR==2{print $4}')
echo
if [ "$MODE" = clean ]; then
  echo "${B}开始清理…${N}"
else
  echo "${B}预览模式（不会删除任何文件，加 --clean 才会真正清理）${N}"
fi
echo

for id in $SELECTED; do run_cat "$id"; done

AFTER_FREE=$(df -k / | awk 'NR==2{print $4}')
echo
if [ "$MODE" = clean ]; then
  echo "${B}完成：共释放约 ${G}$(human "$TOTAL_KB")${N}${B}（磁盘可用空间变化 $(human $((AFTER_FREE-BEFORE_FREE > 0 ? AFTER_FREE-BEFORE_FREE : 0)))）${N}"
else
  echo "${B}预计可释放约 ${G}$(human "$TOTAL_KB")${N}"
fi

if [ "$FAILS" -gt 0 ]; then
  echo
  echo "${Y}有 $FAILS 个路径未能完全清理，通常是权限问题：${N}"
  echo "${Y}  系统设置 → 隐私与安全性 → 完全磁盘访问权限 → 勾选你的终端(Terminal/iTerm)，然后重开终端再试。${N}"
fi
if [ "$MODE" = dry ]; then
  echo
  echo "下一步：${B}./vibe-cleaner.sh --clean${N}（加 ${B}--sudo${N} 清理系统级缓存，${B}--all${N} 包含可选类别，${B}-v${N} 查看明细）"
fi
