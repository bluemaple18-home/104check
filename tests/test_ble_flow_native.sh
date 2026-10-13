#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# 只停用正式入口；測試直接呼叫相同的 Swift 方法與 Process。
cat "$ROOT/Sources/PresenceNative/main.swift" "$ROOT/tests/ble_flow_native.swift" > "$TMP/main.swift"
swiftc -D BLE_FLOW_TEST -module-cache-path "$TMP/cache" "$TMP/main.swift" -o "$TMP/ble-test"
TZ=Asia/Taipei "$TMP/ble-test" "$TMP" "$ROOT/tests/fixtures/ble_arrive_20261013_093215.json"
