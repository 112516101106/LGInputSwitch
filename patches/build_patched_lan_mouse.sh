#!/bin/bash
set -euo pipefail

# Builds headless lan-mouse v0.11.0 (macOS arm64) with LGInputSwitch patches:
#  1. No automatic EnterOnly barrier on incoming connections (prevents cursor freeze on left edge)
#  2. Safe display-bounds clamping on display disconnect (fixes min=0.0, max=-1.0 panic)
#  3. Auto-grab capture on activate when /tmp/lg_forwarding_remote exists
#  4. Non-blocking CGEventTap channels (unbounded notify + try_send) + 500ms reconnect backoff
#
# License note: lan-mouse is GPL-3.0-or-later (https://github.com/feschber/lan-mouse).

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PATCH_FILE="${SCRIPT_DIR}/lan-mouse-v0.11.0.patch"
WORK_DIR="${TMPDIR:-/tmp}/lan-mouse-build-$$"
APP_PATH="/Applications/Lan Mouse.app"

if ! command -v cargo >/dev/null 2>&1; then
  echo "Error: Rust/cargo is required (https://rustup.rs)"
  exit 1
fi

if [ ! -d "$APP_PATH" ]; then
  echo "Error: $APP_PATH not found. Install Lan Mouse v0.11.0 first from:"
  echo "  https://github.com/feschber/lan-mouse/releases/tag/v0.11.0"
  exit 1
fi

trap 'rm -rf "$WORK_DIR"' EXIT
git clone --depth 1 --branch v0.11.0 https://github.com/feschber/lan-mouse.git "$WORK_DIR"
git -C "$WORK_DIR" apply "$PATCH_FILE"

(
  cd "$WORK_DIR"
  CARGO_PROFILE_RELEASE_LTO=false CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16 \
    cargo build --release --no-default-features
)

BACKUP="${HOME}/.lan-mouse.v0.11.0.orig"
if [ ! -f "$BACKUP" ]; then
  cp "$APP_PATH/Contents/MacOS/lan-mouse" "$BACKUP"
  echo "Backed up original binary to $BACKUP"
fi

pkill -f "Lan Mouse.app/Contents/MacOS/lan-mouse" 2>/dev/null || true
sleep 0.4
cp "$WORK_DIR/target/release/lan-mouse" "$APP_PATH/Contents/MacOS/lan-mouse"
chmod +x "$APP_PATH/Contents/MacOS/lan-mouse"
codesign --force --deep --sign - --identifier de.feschber.LanMouse "$APP_PATH"

echo "Installed patched headless lan-mouse into $APP_PATH."
echo "Note: Re-add Lan Mouse (- then +) once in System Settings -> Privacy & Security -> Accessibility."
