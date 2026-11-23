#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CASE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/104-signing-test.XXXXXX")"
trap 'rm -rf "$CASE_DIR"' EXIT
mkdir -p "$CASE_DIR/bin" "$CASE_DIR/Sources/PresenceNative"
cp "$ROOT/scripts/build_presence_app.sh" "$CASE_DIR/build.sh"
cp "$ROOT/Sources/PresenceNative/AppInfo.plist" "$CASE_DIR/Sources/PresenceNative/"
cat >"$CASE_DIR/bin/swift" <<'SH'
#!/bin/bash
printf 'build\n' >> "$CALLS"
mkdir -p .build/debug
printf '隔離編譯產物\n' > .build/debug/presence-native
SH
cat >"$CASE_DIR/bin/codesign" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$CALLS"
SH
cat >"$CASE_DIR/bin/security" <<'SH'
#!/bin/bash
printf '  1) %s "隔離固定身分"\n' "$AVAILABLE_IDENTITY"
SH
cat >"$CASE_DIR/bin/git" <<'SH'
#!/bin/bash
printf '%s\n' "${LOCAL_IDENTITY:-}"
SH
chmod +x "$CASE_DIR/bin/"*
export PATH="$CASE_DIR/bin:/usr/bin:/bin"
export CALLS="$CASE_DIR/calls"
export AVAILABLE_IDENTITY=1234567890ABCDEF1234567890ABCDEF12345678
cd "$CASE_DIR"
for identity in '' '-' '不存在的憑證名稱' AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA; do
  : > "$CALLS"
  if PRESENCE_SIGNING_IDENTITY="$identity" LOCAL_IDENTITY='' bash build.sh >output 2>&1; then
    printf '應拒絕未配置／臨時／不明身分：%s\n' "$identity" >&2; exit 1
  else
    exit_code="$?"
    [[ "$exit_code" -eq 2 ]]
  fi
  [[ ! -s "$CALLS" && ! -e PresenceNative.app ]]
done
for source in environment local_config; do
  : > "$CALLS"
  if [[ "$source" == environment ]]; then
    PRESENCE_SIGNING_IDENTITY="$AVAILABLE_IDENTITY" LOCAL_IDENTITY='' bash build.sh >output
  else
    env -u PRESENCE_SIGNING_IDENTITY LOCAL_IDENTITY="$AVAILABLE_IDENTITY" bash build.sh >output
  fi
  grep -Fx -- "--force --sign $AVAILABLE_IDENTITY PresenceNative.app" "$CALLS"
  grep -Fx -- '--verify --deep --strict PresenceNative.app' "$CALLS"
  [[ -f PresenceNative.app/Contents/MacOS/presence-native ]]
done
printf 'PASS 4個不安全身分拒絕且不編譯／不改App；2種固定身分來源簽章與驗簽\n'
