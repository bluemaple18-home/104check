#!/usr/bin/env bash
set -euo pipefail

APP_DIR="PresenceNative.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache/swift"

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

mkdir -p "$CLANG_MODULE_CACHE_PATH" "$SWIFTPM_MODULECACHE_OVERRIDE"

swift build
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp ".build/debug/presence-native" "$MACOS_DIR/presence-native"
cp "Sources/PresenceNative/AppInfo.plist" "$CONTENTS_DIR/Info.plist"
codesign --force --sign - "$APP_DIR"

printf '%s\n' "$PWD/$APP_DIR"
