#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="上号器2.0.app"
APP_PATH="$SCRIPT_DIR/$APP_NAME"
SRC_DIR="$SCRIPT_DIR/src"
RES_DIR="$APP_PATH/Contents/Resources"
OUT_ZIP="${1:-$HOME/Downloads/上号器2.0-Mac.zip}"
ARCH="${ARCH:-universal}"

PY_FILES=(backend.py cookie_export.py ego_bridge.py quota.py store.py)

echo "[1/4] 校验并同步 Python 后端脚本与本地化资源..."
for f in "${PY_FILES[@]}"; do
  python3 -m py_compile "$SRC_DIR/$f"
  cp "$SRC_DIR/$f" "$RES_DIR/$f"
done

mkdir -p "$RES_DIR/zh-Hans.lproj"
cat > "$RES_DIR/zh-Hans.lproj/InfoPlist.strings" <<'EOF'
"CFBundleDisplayName" = "上号器 2.0";
"CFBundleName" = "上号器2.0";
EOF
INFO_PLIST="$APP_PATH/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleDevelopmentRegion zh-Hans" "$INFO_PLIST" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :CFBundleDevelopmentRegion string zh-Hans" "$INFO_PLIST"
/usr/libexec/PlistBuddy -c "Delete :CFBundleLocalizations" "$INFO_PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :CFBundleLocalizations array" "$INFO_PLIST"
/usr/libexec/PlistBuddy -c "Add :CFBundleLocalizations:0 string zh-Hans" "$INFO_PLIST"

echo "[2/4] 编译 SwiftUI 前端 ($ARCH)..."
compile_arch() {
  local target_arch="$1"
  local out_bin="$2"
  swiftc -O -parse-as-library -target "${target_arch}-apple-macos14.0" \
    "$SRC_DIR/main.swift" \
    "$SRC_DIR/IsolatedWebView.swift" \
    "$SRC_DIR/WebDavSync.swift" \
    "$SRC_DIR/MacUpdater.swift" \
    -lz \
    -o "$out_bin"
}

if [ "$ARCH" = "universal" ]; then
  BIN_ARM="/tmp/muse_launcher_arm64_$$"
  BIN_X64="/tmp/muse_launcher_x86_64_$$"
  trap 'rm -f "$BIN_ARM" "$BIN_X64"' EXIT
  compile_arch "arm64" "$BIN_ARM"
  compile_arch "x86_64" "$BIN_X64"
  lipo -create -output "$APP_PATH/Contents/MacOS/launcher" "$BIN_ARM" "$BIN_X64"
  chmod 755 "$APP_PATH/Contents/MacOS/launcher"
  rm -f "$BIN_ARM" "$BIN_X64"
else
  compile_arch "$ARCH" "$APP_PATH/Contents/MacOS/launcher"
  chmod 755 "$APP_PATH/Contents/MacOS/launcher"
fi

echo "[3/4] 打包 $OUT_ZIP ..."
rm -f "$OUT_ZIP"
(cd "$SCRIPT_DIR" && zip -r -y -q "$OUT_ZIP" "$APP_NAME" -x "*.DS_Store")

if [ "${INSTALL_LOCAL:-1}" = "1" ] && [ -d "/Applications" ]; then
  echo "[4/4] 同步更新本机 /Applications/$APP_NAME ..."
  LOCAL_APP="/Applications/$APP_NAME"
  WAS_RUNNING=0
  if pgrep -f '上号器2.0.app/Contents/MacOS/launcher' >/dev/null 2>&1; then
    WAS_RUNNING=1
    osascript -e 'tell application "上号器2.0" to quit' 2>/dev/null || true
    sleep 1
    pkill -TERM -f '上号器2.0.app/Contents/MacOS/launcher' 2>/dev/null || true
    for _ in 1 2 3 4 5; do
      pgrep -f '上号器2.0.app/Contents/MacOS/launcher' >/dev/null 2>&1 || break
      sleep 0.5
    done
  fi
  STAGE="/tmp/muse_local_install_$$.app"
  BACKUP="/tmp/muse_local_app_backup_prev.app"
  rm -rf "$STAGE" "$BACKUP"
  ditto "$APP_PATH" "$STAGE"
  chmod 755 "$STAGE/Contents/MacOS/launcher"
  chmod 644 "$STAGE/Contents/Resources/"*.py
  xattr -cr "$STAGE" 2>/dev/null || true
  if [ -d "$LOCAL_APP" ]; then mv "$LOCAL_APP" "$BACKUP"; fi
  mv "$STAGE" "$LOCAL_APP"
  touch "$LOCAL_APP"
  if [ "$WAS_RUNNING" = "1" ]; then
    open "$LOCAL_APP"
  fi
  echo "已更新本机: $LOCAL_APP"
else
  echo "[4/4] 跳过本机安装 (INSTALL_LOCAL=${INSTALL_LOCAL:-1})"
fi

ls -lh "$OUT_ZIP"
echo "完成: $OUT_ZIP"
echo "提示: 若需同步远端电脑 (sevendeMacBook-Pro.local)，请通过 local-master-hub 更新 /Applications/${APP_NAME}。"
