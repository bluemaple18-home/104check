#!/usr/bin/env bash
set -euo pipefail

EXPECTED_MODE="${1:-}"
case "$EXPECTED_MODE" in
  arrive|leave) ;;
  *)
    printf 'invalid expected mode: %s\n' "$EXPECTED_MODE" >&2
    exit 2
    ;;
esac

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec /usr/bin/python3 - "$EXPECTED_MODE" "$PROJECT_DIR/PresenceNative.app/Contents/MacOS/presence-native" <<'PY'
import ctypes
import errno
import json
import os
import subprocess
import sys
import time

expected, native = sys.argv[1:]
pgrep = os.environ.get("PRESENCE_PGREP_BIN", "/usr/bin/pgrep")
ps = os.environ.get("PRESENCE_PS_BIN", "/bin/ps")
kill = os.environ.get("PRESENCE_KILL_BIN", "/bin/kill")
argv_bin = os.environ.get("PRESENCE_ARGV_BIN")

def run(command, timeout=2):
    return subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          text=True, timeout=timeout)

def native_argv(pid):
    if argv_bin:
        result = run([argv_bin, str(pid)])
        if result.returncode != 0:
            raise RuntimeError(f"argv_failed pid={pid} status={result.returncode}")
        return json.loads(result.stdout)
    # macOS KERN_PROCARGS2 保留 NUL argv 邊界；ps 的展平字串不能用來推測 token。
    libc = ctypes.CDLL(None, use_errno=True)
    mib = (ctypes.c_int * 3)(1, 49, int(pid))
    size = ctypes.c_size_t(0)
    if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))
    if not 0 < size.value <= 1048576:
        raise RuntimeError(f"argv_size_invalid pid={pid}")
    buffer = ctypes.create_string_buffer(size.value)
    if libc.sysctl(mib, 3, buffer, ctypes.byref(size), None, 0) != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))
    raw = buffer.raw[:size.value]
    argc = ctypes.c_int.from_buffer_copy(raw[:ctypes.sizeof(ctypes.c_int)]).value
    executable, rest = raw[ctypes.sizeof(ctypes.c_int):].split(b"\0", 1)
    args = rest.lstrip(b"\0").split(b"\0")[:argc]
    if argc < 1 or len(args) != argc or any(not value for value in args[:1]):
        raise RuntimeError(f"argv_invalid pid={pid}")
    return {"executable": os.fsdecode(executable), "argv": [os.fsdecode(arg) for arg in args]}

def snapshot(pid):
    result = run([ps, "-ww", "-p", str(pid), "-o", "lstart=", "-o", "command="])
    if result.returncode == 1 and not result.stdout.strip() and not result.stderr.strip():
        return None
    if result.returncode != 0:
        raise RuntimeError(f"ps_failed pid={pid} status={result.returncode} {result.stderr.strip()}")
    parts = result.stdout.strip().split(None, 5)
    if len(parts) != 6:
        raise RuntimeError(f"identity_unavailable pid={pid}")
    try:
        args = native_argv(pid)
    except OSError as exc:
        if exc.errno == errno.ESRCH:
            return None
        raise
    return (tuple(parts[:5]), parts[5], args)

def mode(snapshot):
    data = snapshot[2]
    if not isinstance(data, dict) or data.get("executable") != native:
        return None
    args = data.get("argv")
    if not isinstance(args, list) or not args or args[0] != native or any(not isinstance(arg, str) for arg in args):
        return None
    values = {"--seconds", "--target", "--log", "--state", "--arrive-command", "--leave-command",
              "--absence-minutes", "--checkout-start", "--present-rssi-threshold", "--monitor-timeout-minutes"}
    flags = []
    monitor = 0
    index = 1
    while index < len(args):
        arg = args[index]
        if arg in values:
            # 值含模式字樣也不能變成旗標；缺值與未知 option 一律保留。
            if index + 1 >= len(args) or any(flag in args[index + 1] for flag in ("--stop-after-arrive", "--stop-after-leave")):
                return None
            index += 2
            continue
        if arg == "--monitor":
            monitor += 1
        elif arg in ("--stop-after-arrive", "--stop-after-leave"):
            flags.append(arg[13:])
        elif arg != "--all":
            return None
        index += 1
    return flags[0] if monitor == 1 and len(flags) == 1 else None

try:
    found = run([pgrep, "-x", "presence-native"])
except (OSError, subprocess.TimeoutExpired) as exc:
    print(f"pgrep_failed error={exc}", file=sys.stderr)
    raise SystemExit(1)
if found.returncode == 1:
    raise SystemExit(0)
if found.returncode != 0:
    print(f"pgrep_failed status={found.returncode} {found.stderr.strip()}", file=sys.stderr)
    raise SystemExit(1)

failed = False
for pid in dict.fromkeys(found.stdout.split()):
    if not pid.isdigit() or int(pid) <= 1:
        print(f"invalid_monitor_pid value={pid}", file=sys.stderr)
        failed = True
        continue
    try:
        original = snapshot(pid)
        if original is None:
            print(f"monitor_vanished pid={pid}")
            continue
        actual = mode(original)
        if actual is None or actual == expected:
            continue
        current = snapshot(pid)
        if current is None:
            print(f"monitor_vanished pid={pid}")
            continue
        if current != original:
            raise RuntimeError(f"monitor_identity_changed pid={pid}")
        # 裸 PID 無法將驗證與 signal 原子綁定；此快照縮小競態，不能完全消除 PID reuse。
        sent = run([kill, "-TERM", pid])
        current = snapshot(pid)
        if current is None:
            if sent.returncode != 0:
                print(f"monitor_vanished pid={pid}")
            else:
                print(f"stopped_mismatched_monitor pid={pid} actual={actual} expected={expected}")
            continue
        if sent.returncode != 0:
            raise RuntimeError(f"monitor_signal_failed pid={pid} status={sent.returncode} {sent.stderr.strip()}")
        deadline = time.monotonic() + 2
        while current == original and time.monotonic() < deadline:
            time.sleep(.05)
            current = snapshot(pid)
        if current is not None:
            raise RuntimeError(f"monitor_exit_unconfirmed pid={pid}")
        print(f"stopped_mismatched_monitor pid={pid} actual={actual} expected={expected}")
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as exc:
        print(str(exc), file=sys.stderr)
        failed = True
raise SystemExit(1 if failed else 0)
PY
