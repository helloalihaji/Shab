#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
APP_NAME="Shab"
BUNDLE_ID="com.alirezahaji.subdim"
BUILD_APP="$SCRIPT_DIR/build/$APP_NAME.app"
INSTALL_APP="/Applications/$APP_NAME.app"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$LAUNCH_AGENTS_DIR/$BUNDLE_ID.plist"
USER_UID="$(id -u)"

rm -rf "$BUILD_APP"
mkdir -p "$BUILD_APP/Contents/MacOS" "$BUILD_APP/Contents/Resources"

swiftc \
    -O \
    -swift-version 6 \
    -parse-as-library \
    -framework AppKit \
    -framework ApplicationServices \
    -framework Carbon \
    -framework CoreGraphics \
    -framework QuartzCore \
    "$SCRIPT_DIR/Sources/DisplayHardware.swift" \
    "$SCRIPT_DIR/Sources/BrightnessController.swift" \
    "$SCRIPT_DIR/Sources/BrightnessHUD.swift" \
    "$SCRIPT_DIR/Sources/KeyInterceptor.swift" \
    "$SCRIPT_DIR/Sources/MenuBarController.swift" \
    "$SCRIPT_DIR/Sources/SubDimApp.swift" \
    -o "$BUILD_APP/Contents/MacOS/$APP_NAME"

cp "$SCRIPT_DIR/Resources/Info.plist" "$BUILD_APP/Contents/Info.plist"
cp "$SCRIPT_DIR/Resources/AppIcon.icns" "$BUILD_APP/Contents/Resources/AppIcon.icns"
codesign --force --deep --identifier "$BUNDLE_ID" --sign - "$BUILD_APP"

mkdir -p "$LAUNCH_AGENTS_DIR"
launchctl bootout "gui/$USER_UID/$BUNDLE_ID" 2>/dev/null || true
killall "SubDim" 2>/dev/null || true
killall "$APP_NAME" 2>/dev/null || true
sleep 0.5

rm -rf "$INSTALL_APP" "/Applications/SubDim.app" "$SCRIPT_DIR/build/SubDim.app"
cp -R "$BUILD_APP" "$INSTALL_APP"

cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$BUNDLE_ID</string>
    <key>ProgramArguments</key>
    <array>
        <string>$INSTALL_APP/Contents/MacOS/$APP_NAME</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
PLIST

launchctl bootstrap "gui/$USER_UID" "$PLIST_PATH"
launchctl kickstart -k "gui/$USER_UID/$BUNDLE_ID"

echo "Installed and started $APP_NAME at $INSTALL_APP ($BUNDLE_ID)."
