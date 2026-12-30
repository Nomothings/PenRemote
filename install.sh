#!/bin/zsh
# Compile and install /Applications/PenRemote.app (v1.2.0) on macOS.

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    print -u2 "请在 macOS 终端中运行此脚本。"
    exit 1
fi

UID_NUM="$(/usr/bin/id -u)"
if [[ "$UID_NUM" -eq 0 ]]; then
    print -u2 "请不要直接用 sudo 运行 install.sh。"
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_PATH="/Applications/PenRemote.app"
BIN_PATH="${APP_PATH}/Contents/MacOS/PenRemote"
LABEL="io.github.nomothings.pen-remote"
AGENT_PLIST="${HOME}/Library/LaunchAgents/${LABEL}.plist"

if ! /usr/bin/xcode-select -p >/dev/null 2>&1 || ! /usr/bin/clang --version >/dev/null 2>&1; then
    print "未检测到 Xcode Command Line Tools (clang)，正在触发系统安装弹窗..."
    /usr/bin/xcode-select --install 2>/dev/null || true
    print "请点击弹窗里的「安装」，安装完成后再重新运行: zsh ${SCRIPT_DIR}/install.sh"
    exit 2
fi

NEED_SUDO=0
if [[ ! -w /Applications ]] || { [[ -e "$APP_PATH" ]] && [[ ! -w "$APP_PATH" ]]; }; then
    NEED_SUDO=1
    print "写入 ${APP_PATH} 需要管理员权限，请输入开机密码："
    sudo -v
fi

run_priv() {
    if [[ "$NEED_SUDO" -eq 1 ]]; then
        sudo "$@"
    else
        "$@"
    fi
}

print "==> 1/4 停止旧进程并重置笔侧键映射..."
/bin/launchctl bootout "gui/${UID_NUM}/${LABEL}" 2>/dev/null || true
/usr/bin/killall PenRemote 2>/dev/null || true
/usr/bin/hidutil property --set '{"UserKeyMapping":[]}' >/dev/null 2>&1 || true

print "==> 2/4 编译 /Applications/PenRemote.app (v1.2.0)..."
TMP_BIN="$(/usr/bin/mktemp /tmp/penremote.XXXXXX)"
trap '/bin/rm -f "$TMP_BIN"' EXIT

/usr/bin/clang -Wall -Wextra -Werror -O2 -fobjc-arc -fblocks \
    -framework AppKit -framework ApplicationServices -framework Foundation \
    "${SCRIPT_DIR}/PenRemote.m" -o "$TMP_BIN"

run_priv /bin/rm -rf "$APP_PATH"
run_priv /bin/mkdir -p "${APP_PATH}/Contents/MacOS"
run_priv /usr/bin/install -m 0755 "$TMP_BIN" "$BIN_PATH"
/bin/rm -f "$TMP_BIN"

run_priv /usr/bin/tee "${APP_PATH}/Contents/Info.plist" >/dev/null <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleDisplayName</key><string>PenRemote</string>
  <key>CFBundleExecutable</key><string>PenRemote</string>
  <key>CFBundleIdentifier</key><string>io.github.nomothings.pen-remote</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>PenRemote</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.2.0</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
run_priv /usr/bin/codesign --force --deep --sign - "$APP_PATH" >/dev/null 2>&1 || true

print "==> 3/4 注册登录自启 LaunchAgent..."
/bin/mkdir -p "${HOME}/Library/LaunchAgents"
/bin/cat > "$AGENT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${BIN_PATH}</string>
  </array>
  <key>LimitLoadToSessionType</key>
  <array>
    <string>Aqua</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key><false/>
  </dict>
</dict>
</plist>
EOF
/bin/chmod 0644 "$AGENT_PLIST"

print "==> 4/4 启动 PenRemote..."
/bin/launchctl enable "gui/${UID_NUM}/${LABEL}" 2>/dev/null || true
/bin/launchctl bootstrap "gui/${UID_NUM}" "$AGENT_PLIST"

print ""
print "PenRemote v1.2.0 已安装并启动（菜单栏右上角会出现铅笔图标）。"
print "首次授权（macOS 27.3）："
print "  系统设置 → 隐私与安全性 → 系统与App保护覆盖 → 点「+」→ 选取 /Applications/PenRemote.app → 选「覆盖系统保护」"
print "  授权生效后，菜单栏铅笔旁的感叹号会在 2 秒内自动消失。"
print ""
print "卸载：zsh ${SCRIPT_DIR}/uninstall.sh"
