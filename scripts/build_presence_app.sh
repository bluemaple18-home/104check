#!/usr/bin/env bash
set -euo pipefail

APP_DIR="PresenceNative.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache/clang"

swift build
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp ".build/debug/presence-native" "$MACOS_DIR/presence-native"
cp "Sources/PresenceNative/AppInfo.plist" "$CONTENTS_DIR/Info.plist"
codesign --force --sign - "$APP_DIR"

printf '%s\n' "$PWD/$APP_DIR"
