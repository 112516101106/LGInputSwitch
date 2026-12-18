#!/bin/bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR"

# 1. Build CLI binary (arm64 Apple Silicon, macOS 13+)
clang -O2 -Wall -arch arm64 -mmacosx-version-min=13.0 -framework CoreFoundation -framework IOKit \
  ddc.c cli.c -o lgswitch

# 2. Compile C object for Swift app
clang -O2 -Wall -arch arm64 -mmacosx-version-min=13.0 -c ddc.c -o ddc.o

# 3. Build .app bundle
APP="LGInputSwitch.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -target arm64-apple-macos13.0 \
  -import-objc-header ddc.h \
  App.swift ddc.o \
  -framework Cocoa -framework Carbon -framework CoreFoundation -framework IOKit \
  -o "$APP/Contents/MacOS/LGInputSwitch"

cat > "$APP/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>LGInputSwitch</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.LGInputSwitch</string>
    <key>CFBundleName</key>
    <string>LGInputSwitch</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.1.4</string>
    <key>CFBundleVersion</key>
    <string>214</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
EOF

# Ad-hoc sign so macOS Gatekeeper / local launch stays clean
codesign --force --deep --sign - "$APP"
rm -f ddc.o

echo "Built: $DIR/lgswitch and $DIR/$APP"
