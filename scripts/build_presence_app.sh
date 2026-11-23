#!/usr/bin/env bash
set -euo pipefail

# 固定憑證與 App 識別碼才能延續隱私授權；禁止默默退回每版不同的臨時簽章。
SIGNING_IDENTITY="${PRESENCE_SIGNING_IDENTITY:-$(git config --local --get presence.signingIdentity || true)}"
if [[ ! "$SIGNING_IDENTITY" =~ ^[[:xdigit:]]{40}$ ]]; then
  printf '請配置固定簽章憑證的 SHA-1：PRESENCE_SIGNING_IDENTITY 或 git config --local presence.signingIdentity。\n' >&2
  exit 2
fi
if ! security find-identity -v -p codesigning |
  awk -v identity="$SIGNING_IDENTITY" 'toupper($2) == toupper(identity) { found = 1 } END { exit !found }'; then
  printf '固定簽章身分不存在、無效或無法讀取；停止建置，不變更正式 App。\n' >&2
  exit 2
fi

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
codesign --force --sign "$SIGNING_IDENTITY" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

printf '%s\n' "$PWD/$APP_DIR"
