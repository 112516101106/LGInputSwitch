#!/bin/bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "Chạy bằng sudo: sudo $0"
  exit 1
fi

/usr/bin/pmset -a disablesleep 0 || true
/bin/rm -f /tmp/lg_suppress_awdl
/sbin/ifconfig awdl0 up 2>/dev/null || true
/bin/launchctl bootout system/com.local.lginputswitch.failsafe 2>/dev/null || true
rm -f /Library/LaunchDaemons/com.local.lginputswitch.failsafe.plist
rm -f /usr/local/libexec/lginputswitch-failsafe.sh
rm -f /etc/sudoers.d/lginputswitch-pmset
echo "Đã gỡ bỏ helper & khôi phục pmset disablesleep = 0 + awdl0 up."
