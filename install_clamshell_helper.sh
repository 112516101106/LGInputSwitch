#!/bin/bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "Chạy bằng sudo: sudo $0"
  exit 1
fi

TARGET_USER="${SUDO_USER:-}"
if [ -z "$TARGET_USER" ] || [ "$TARGET_USER" = "root" ]; then
  echo "Không xác định được user macOS (chạy bằng sudo từ tài khoản user thường)."
  exit 1
fi

# 1. Least-privilege sudoers rule (ONLY pmset disablesleep 0/1 and ifconfig awdl0 down/up)
SUDOERS_FILE="/etc/sudoers.d/lginputswitch-pmset"
TMP_SUDOERS="${SUDOERS_FILE}.tmp.$$"
cat > "$TMP_SUDOERS" << EOF
# Managed by LGInputSwitch — allows toggling clamshell sleep & awdl0 anti-lag only
${TARGET_USER} ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1, /sbin/ifconfig awdl0 down, /sbin/ifconfig awdl0 up
EOF
chmod 0440 "$TMP_SUDOERS"
chown root:wheel "$TMP_SUDOERS"
/usr/sbin/visudo -cf "$TMP_SUDOERS"
mv "$TMP_SUDOERS" "$SUDOERS_FILE"

# 2. Crash-proof Fail-Safe Watchdog:
#    - Restores normal sleep if on Battery or LGInputSwitch is not running
#    - Restores awdl0 (AirDrop) if LGInputSwitch is not running
mkdir -p /usr/local/libexec
WATCHDOG="/usr/local/libexec/lginputswitch-failsafe.sh"
cat > "$WATCHDOG" << 'EOF'
#!/bin/bash
APP_ALIVE=0
if /usr/bin/pgrep -x LGInputSwitch >/dev/null 2>&1; then
  APP_ALIVE=1
fi

if /usr/bin/pmset -g 2>/dev/null | /usr/bin/grep -Eq "SleepDisabled[[:space:]]+1"; then
  if ! /usr/bin/pmset -g batt 2>/dev/null | /usr/bin/grep -q "AC Power"; then
    /usr/bin/pmset -a disablesleep 0
    if /usr/sbin/ioreg -r -k AppleClamshellState -d 4 2>/dev/null | /usr/bin/grep -q '"AppleClamshellState" = Yes'; then
      /usr/bin/pmset sleepnow 2>/dev/null || true
    fi
  elif [ "$APP_ALIVE" -eq 0 ]; then
    /usr/bin/pmset -a disablesleep 0
  fi
fi

if [ "$APP_ALIVE" -eq 0 ] && [ -f /tmp/lg_suppress_awdl ]; then
  /bin/rm -f /tmp/lg_suppress_awdl
  /sbin/ifconfig awdl0 up 2>/dev/null || true
fi
EOF
chmod 0755 "$WATCHDOG"
chown root:wheel "$WATCHDOG"

PLIST="/Library/LaunchDaemons/com.local.lginputswitch.failsafe.plist"
cat > "$PLIST" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.local.lginputswitch.failsafe</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/local/libexec/lginputswitch-failsafe.sh</string>
    </array>
    <key>StartInterval</key>
    <integer>30</integer>
    <key>RunAtLoad</key>
    <true/>
</dict>
</plist>
EOF
chmod 0644 "$PLIST"
chown root:wheel "$PLIST"
/bin/launchctl bootout system/com.local.lginputswitch.failsafe 2>/dev/null || true
/bin/launchctl bootstrap system "$PLIST"

echo "OK! Đã cấp quyền pmset + awdl0 cho user '${TARGET_USER}' + Fail-Safe watchdog."
