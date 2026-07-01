#!/usr/bin/env bash
set -euo pipefail

# 關掉會搶走 Chrome AppleScript target 的臨時測試 profile；不碰正常 Chrome。
CONFLICTING_USER_DATA_DIR="/private/tmp/top10_research_map_chrome"

pids="$(
  /bin/ps ax -o pid=,command= | /usr/bin/awk -v user_data_dir="$CONFLICTING_USER_DATA_DIR" '
    /\/Applications\/Google Chrome\.app\/Contents\/MacOS\/Google Chrome/ && index($0, "--user-data-dir=" user_data_dir) {
      print $1
    }
  '
)"

[[ -z "$pids" ]] && exit 0

while IFS= read -r pid; do
  [[ -z "$pid" ]] && continue
  /bin/kill "$pid" 2>/dev/null || true
  printf 'closed_conflicting_chrome pid=%s user_data_dir=%s\n' "$pid" "$CONFLICTING_USER_DATA_DIR"
done <<< "$pids"
