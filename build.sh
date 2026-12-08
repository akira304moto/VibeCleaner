#!/bin/bash
# 在只有命令行工具（没有 Xcode）的 Mac 上，把 Sources/ 编译并打包成 build/VibeCleaner.app
#
# 目录结构:
#   build.sh            入口（本脚本）
#   Sources/            Swift 源码（main.swift）
#   Resources/          AppIcon.icns / AppIcon.png / Info.plist
#   Tools/              make-icon.swift（生成图标）、setup-signing.sh（本地自签名证书配置）
#   build/              编译产物 VibeCleaner.app 和中间文件（可随时删除）
#   Backups/            历史备份
#
# 用法:
#   ./build.sh            编译（源码和资源都没变时直接跳过）
#   ./build.sh --install  编译并直接安装到 /Applications/VibeCleaner.app（绕开 iCloud 扩展属性污染）
#   ./build.sh --run      编译后打开（配合 --install 则打开 /Applications 里的版本）
#   ./build.sh --force    强制重新编译
#   ./build.sh --icon     强制重新生成图标
#   ./build.sh --clean    删除 build/ 目录
#   ./build.sh -h         显示帮助
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="VibeCleaner"
SRC_DIR="Sources"
RES_DIR="Resources"
TOOLS_DIR="Tools"
BUILD_DIR="build"
STAGE_DIR="${TMPDIR:-/tmp}/vibecleaner-stage.$$"   # 放在 Documents 之外，避免文件同步/系统不断给文件加扩展属性导致 codesign 偶发失败
APP="$BUILD_DIR/$APP_NAME.app"
INSTALL_APP="/Applications/$APP_NAME.app"
BIN="$APP/Contents/MacOS/$APP_NAME"

RUN=0; FORCE=0; ICON=0; INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --run)     RUN=1 ;;
    --force)   FORCE=1 ;;
    --icon)    ICON=1 ;;
    --install) INSTALL=1 ;;
    --clean)   rm -rf "$BUILD_DIR"; echo "已删除 $BUILD_DIR/"; exit 0 ;;
    -h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "未知参数: $arg（用 -h 查看帮助）"; exit 1 ;;
  esac
done

if ! command -v swiftc >/dev/null 2>&1; then
  echo "未找到 swiftc。请先安装命令行工具:  xcode-select --install"
  exit 1
fi

mkdir -p "$BUILD_DIR"

# ── 1. 图标：只在缺失 / 绘制脚本更新 / 手动要求时重新生成；失败不影响编译 ──
ICNS="$RES_DIR/AppIcon.icns"
if [ "$ICON" = 1 ] || [ ! -f "$ICNS" ] || [ "$TOOLS_DIR/make-icon.swift" -nt "$ICNS" ]; then
  echo "生成图标…"
  if swiftc -O "$TOOLS_DIR/make-icon.swift" -o "$BUILD_DIR/.make-icon" >/dev/null 2>&1 \
     && "$BUILD_DIR/.make-icon" "$RES_DIR" >/dev/null 2>&1; then
    echo "图标已生成"
  elif [ -f "$ICNS" ]; then
    echo "（图标生成失败，沿用现有 AppIcon.icns）"
  else
    echo "（图标生成失败且没有现成图标，将使用默认图标）"
  fi
  rm -f "$BUILD_DIR/.make-icon"
fi

# ── 2. 是否需要重新编译：产物比所有源码和资源都新就跳过 ──
BUILT_FRESH=0
if [ "$FORCE" = 0 ] && [ -x "$BIN" ] \
   && [ -z "$(find "$SRC_DIR" "$RES_DIR" -type f -newer "$BIN" -print -quit)" ]; then
  echo "已是最新，跳过编译（--force 可强制重新编译）"
else
  BUILT_FRESH=1
  # 先在暂存目录里完整做好，成功后再替换旧应用——编译失败不会弄丢能用的版本
  rm -rf "$STAGE_DIR"
  mkdir -p "$STAGE_DIR/$APP_NAME.app/Contents/MacOS" "$STAGE_DIR/$APP_NAME.app/Contents/Resources"

  echo "编译中…（$(swiftc --version 2>&1 | head -1)）"
  swiftc -O -swift-version 5 -suppress-warnings "$SRC_DIR"/*.swift \
    -o "$STAGE_DIR/$APP_NAME.app/Contents/MacOS/$APP_NAME"

  cp "$RES_DIR/Info.plist" "$STAGE_DIR/$APP_NAME.app/Contents/Info.plist"
  if [ -f "$ICNS" ]; then
    cp "$ICNS" "$STAGE_DIR/$APP_NAME.app/Contents/Resources/AppIcon.icns"
  fi

  # 用固定的本地自签名证书签名：身份不随编译变化，完全磁盘访问权限只需授权一次
  # （ad-hoc 签名的身份是二进制哈希，每次编译都变，系统会当成新应用）
  xattr -cr "$STAGE_DIR/$APP_NAME.app" 2>/dev/null || true    # 清掉扩展属性/Finder 信息，否则 codesign 报 detritus
  SIGN_ID="$(bash "$TOOLS_DIR/setup-signing.sh" 2>/dev/null | tail -1 || true)"
  if [ -n "$SIGN_ID" ] && codesign --force --deep --sign "$SIGN_ID" \
       --identifier local.vibecleaner.app "$STAGE_DIR/$APP_NAME.app" >/dev/null 2>&1; then
    echo "已用固定证书签名：$SIGN_ID"
  else
    echo "（固定证书签名失败，退回 ad-hoc 签名；每次编译后需要重新授权完全磁盘访问权限）"
    codesign --force --deep --sign - "$STAGE_DIR/$APP_NAME.app" >/dev/null 2>&1 || true
  fi

  if [ "$INSTALL" = 1 ]; then
    rm -rf "$INSTALL_APP"
    cp -R "$STAGE_DIR/$APP_NAME.app" "$INSTALL_APP"
    xattr -cr "$INSTALL_APP" 2>/dev/null || true
    echo "已直装至: $INSTALL_APP"
  fi

  rm -rf "$APP"
  mv "$STAGE_DIR/$APP_NAME.app" "$APP"
  rm -rf "$STAGE_DIR"
fi

if [ "$INSTALL" = 1 ] && [ "$BUILT_FRESH" = 0 ]; then
  rm -rf "$INSTALL_APP"
  cp -R "$APP" "$INSTALL_APP"
  xattr -cr "$INSTALL_APP" 2>/dev/null || true
  echo "已安装至: $INSTALL_APP"
fi

if [ "$INSTALL" = 1 ]; then
  if codesign --verify --deep --strict "$INSTALL_APP" >/dev/null 2>&1; then
    echo "签名校验通过: $INSTALL_APP"
  else
    echo "警告: $INSTALL_APP 签名校验未通过" >&2
  fi
fi

echo "完成: $(pwd)/$APP"
if [ "$RUN" = 1 ]; then
  if [ "$INSTALL" = 1 ]; then open "$INSTALL_APP"; else open "$APP"; fi
fi
