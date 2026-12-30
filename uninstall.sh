#!/bin/zsh
# Uninstall PenRemote.app and clear UserKeyMapping.

set -euo pipefail

UID_NUM="$(/usr/bin/id -u)"
if [[ "$UID_NUM" -eq 0 ]]; then
    print -u2 "请不要直接用 sudo 运行 uninstall.sh。"
    exit 1
fi

LABEL="io.github.nomothings.pen-remote"
APP_PATH="/Applications/PenRemote.app"

/bin/launchctl bootout "gui/${UID_NUM}/${LABEL}" 2>/dev/null || true
/bin/rm -f "${HOME}/Library/LaunchAgents/${LABEL}.plist"
/usr/bin/killall PenRemote 2>/dev/null || true

if [[ -e "$APP_PATH" ]]; then
    if [[ -w /Applications && -w "$APP_PATH" ]]; then
        /bin/rm -rf "$APP_PATH"
    else
        sudo /bin/rm -rf "$APP_PATH"
    fi
fi

/usr/bin/hidutil property --set '{"UserKeyMapping":[]}' >/dev/null 2>&1 || true
print "PenRemote 已卸载，笔侧键映射已清零。"
