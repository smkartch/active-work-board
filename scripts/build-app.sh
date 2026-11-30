#!/bin/sh
# Builds Active Work.app from the Swift package.
#   scripts/build-app.sh            builds into ./build/Active Work.app
#   scripts/build-app.sh --install  also copies it to ~/Applications
set -eu
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)/ActiveWork"

APP="build/Active Work.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ActiveWork"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Personal settings live in local.env, which git ignores. See local.env.example.
if [ -f local.env ]; then . ./local.env; fi
if [ -n "${BUNDLE_ID:-}" ]; then
  plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$APP/Contents/Info.plist"
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP" >/dev/null
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Active Work.app"
  cp -R "$APP" "$HOME/Applications/"
  echo "Installed to ~/Applications/Active Work.app"
fi
