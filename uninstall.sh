#!/bin/zsh
set -euo pipefail

APP_NAME="SubDim"
BUNDLE_ID="com.alirezahaji.subdim"
INSTALL_APP="/Applications/$APP_NAME.app"
PLIST_PATH="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
USER_UID="$(id -u)"

launchctl bootout "gui/$USER_UID/$BUNDLE_ID" 2>/dev/null || true
killall "$APP_NAME" 2>/dev/null || true
rm -f "$PLIST_PATH"
rm -rf "$INSTALL_APP"

echo "Uninstalled $APP_NAME."
