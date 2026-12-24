#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="MacPulse"
BUILD_DIR="$ROOT/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
INSTALL_DIR="/Applications"
if [ ! -w "$INSTALL_DIR" ]; then
  INSTALL_DIR="$HOME/Applications"
  mkdir -p "$INSTALL_DIR"
fi
INSTALL_PATH="$INSTALL_DIR/$APP_NAME.app"
STAGED_PATH="$INSTALL_DIR/.$APP_NAME.app.new"
BACKUP_PATH="$INSTALL_DIR/.$APP_NAME.app.bak"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "Compiling $APP_NAME v2.0 (Swift 6 strict concurrency, arm64 -O)..."
swiftc \
  -O \
  -swift-version 6 \
  -target arm64-apple-macos13.0 \
  -framework SwiftUI \
  -framework AppKit \
  -framework Foundation \
  -framework Security \
  -framework ServiceManagement \
  "$ROOT/Sources/SystemMetrics.swift" \
  "$ROOT/Sources/CleanerEngine.swift" \
  "$ROOT/Sources/ScheduleManager.swift" \
  "$ROOT/Sources/L10n.swift" \
  "$ROOT/Sources/AIAdvisor.swift" \
  "$ROOT/Sources/AppState.swift" \
  "$ROOT/Sources/ContentView.swift" \
  "$ROOT/Sources/MacPulseApp.swift" \
  "$ROOT/Sources/main.swift" \
  -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

cp "$ROOT/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

# Prefer a stable local code-signing identity if present, else ad-hoc
SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/{print $2; exit}')
if [ -n "${SIGN_ID:-}" ]; then
  echo "Signing with stable identity: $SIGN_ID"
  codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE"
else
  echo "Signing ad-hoc (no Apple Development identity found)"
  codesign --force --deep --sign - "$APP_BUNDLE"
fi

# Safe staged atomic-ish install with rollback on failure
rm -rf "$STAGED_PATH" "$BACKUP_PATH"
cp -R "$APP_BUNDLE" "$STAGED_PATH"
if [ -d "$INSTALL_PATH" ]; then
  mv "$INSTALL_PATH" "$BACKUP_PATH"
fi
if mv "$STAGED_PATH" "$INSTALL_PATH"; then
  rm -rf "$BACKUP_PATH"
else
  [ -d "$BACKUP_PATH" ] && mv "$BACKUP_PATH" "$INSTALL_PATH"
  echo "Install failed; restored previous version." >&2
  exit 1
fi

mkdir -p "$HOME/.local/bin"
ln -sf "$INSTALL_PATH/Contents/MacOS/$APP_NAME" "$HOME/.local/bin/macpulse"

echo "Installed: $INSTALL_PATH"
echo "CLI symlink: $HOME/.local/bin/macpulse"
