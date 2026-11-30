#!/usr/bin/env python3
"""只恢復指定 Chrome 設定檔的首頁，不執行網頁腳本或打卡。"""
import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import sys


def command(argv, root):
    # run 在 timeout／例外（含 TERM handler）會 kill 並 wait 子程序後才離開。
    return subprocess.run(argv, cwd=str(root), capture_output=True, text=True,
                          timeout=20, check=False)


def native(phase, profile, root):
    result = command(["/usr/bin/osascript", "-l", "JavaScript",
                      str(root / "scripts/ensure_chrome_home.js"), phase, profile], root)
    if result.returncode:
        raise RuntimeError("native_error")
    payload = json.loads(result.stdout)
    status = payload["status"]
    if status not in {"existing", "missing", "profile_missing", "closed", "ambiguous",
                      "created", "profile_unavailable"}:
        raise RuntimeError("native_invalid_status")
    return payload


def terminate(signum, frame):
    raise RuntimeError("terminated")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inspect", action="store_true")
    parser.add_argument("--report", action="store_true")
    parser.add_argument("--profile", help="單次覆寫設定檔名稱，不寫入本機設定")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    lock = root / "logs/.punch_104.lock"
    pid_path = lock / "pid"
    pid = str(os.getpid()) + "\n"
    identity = None
    pid_identity = None
    pid_complete = False
    previous_term = signal.signal(signal.SIGTERM, terminate)

    def report(status):
        if args.report or status == "created":
            print("chrome_home " + {"closed": "chrome_closed"}.get(status, status))

    try:
        profile = args.profile
        if profile is None:
            config = command(["git", "config", "--local", "--get", "presence.chromeProfileName"], root)
            if config.returncode == 1:
                return 0
            if config.returncode:
                raise RuntimeError("config_error")
            profile = config.stdout
        profile = profile.strip()
        if not profile:
            return 0
        snapshot = native("inspect", profile, root)
        status = snapshot["status"]
        if args.inspect:
            print(json.dumps(snapshot, ensure_ascii=False))
            return 0
        if status in {"closed", "existing"}:
            report(status)
            return 0
        if status not in {"missing", "profile_missing"}:
            raise RuntimeError(status)
        # 沿用 mkdir + 活 PID 協定；本入口不清任何既有鎖。
        saved_mask = signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGTERM, signal.SIGINT})
        try:
            try:
                lock.mkdir()
            except FileExistsError:
                report("busy")
                return 0
            stat = lock.stat()
            identity = (stat.st_dev, stat.st_ino)
            with pid_path.open("x", encoding="ascii") as handle:
                stat = os.fstat(handle.fileno())
                pid_identity = (stat.st_dev, stat.st_ino)
                handle.write(pid)
            pid_complete = True
        finally:
            signal.pthread_sigmask(signal.SIG_SETMASK, saved_mask)
        capacity = command(["bash", str(root / "scripts/cleanup_logs.sh")], root)
        if capacity.returncode:
            raise RuntimeError("capacity_denied")
        status = native("ensure", profile, root)["status"]
        if status not in {"existing", "created", "closed", "profile_unavailable"}:
            raise RuntimeError(status)
        report(status)
        return 0
    except subprocess.TimeoutExpired:
        print("chrome_home timeout", file=sys.stderr)
        return 1
    except (RuntimeError, OSError, ValueError, KeyError, TypeError) as error:
        # 不把網頁標題、網址或原生錯誤長文寫入既有 log。
        detail = str(error) if isinstance(error, RuntimeError) else "command_error"
        print("chrome_home " + detail, file=sys.stderr)
        return 1
    finally:
        if identity is not None:
            saved_mask = signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGTERM, signal.SIGINT})
            try:
                stat = lock.stat()
                if (stat.st_dev, stat.st_ino) == identity:
                    try:
                        stat = pid_path.lstat()
                    except FileNotFoundError:
                        lock.rmdir()
                    else:
                        # ENOSPC 可能留下空／部分 PID；只清自建 inode 的預期內容。
                        if (stat.st_dev, stat.st_ino) == pid_identity:
                            content = pid_path.read_bytes()
                            expected = pid.encode("ascii")
                            if content == expected or (not pid_complete and expected.startswith(content)):
                                pid_path.unlink()
                                lock.rmdir()
            except OSError:
                pass
            finally:
                signal.pthread_sigmask(signal.SIG_SETMASK, saved_mask)
        signal.signal(signal.SIGTERM, previous_term)


if __name__ == "__main__":
    sys.exit(main())
