"""離線驗證真正入口；所有外部命令均攔截，不接觸正式 Chrome。"""
import contextlib
import errno
import io
import json
import os
from pathlib import Path
import runpy
import signal
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
HELPER = ROOT / "scripts/ensure_chrome_home.py"


class HelperTests(unittest.TestCase):
    def invoke(self, status="missing", ensure="created", inspect=False,
               profile="測試工作", busy=False, capacity=0, failure=None, report=False, override=None):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            script = root / "scripts/ensure_chrome_home.py"
            script.parent.mkdir()
            script.write_text(HELPER.read_text())
            (script.parent / "ensure_chrome_home.js").write_text(
                (HELPER.parent / "ensure_chrome_home.js").read_text())
            logs = root / "logs"
            logs.mkdir()
            state = logs / "presence_state.json"
            state.write_text('{"didArrive": true, "automationBlocked": true}')
            lock = logs / ".punch_104.lock"
            if busy:
                lock.mkdir()
                (lock / "pid").write_text("foreign")
            calls = []
            original_open = Path.open

            def failing_pid_open(path, *args, **kwargs):
                mode = args[0] if args else kwargs.get("mode", "r")
                if path.resolve() != (lock / "pid").resolve() or mode not in ("w", "x") or not str(failure).startswith("pid_"):
                    return original_open(path, *args, **kwargs)
                if failure == "pid_absent":
                    raise OSError(errno.ENOSPC, "mock disk full")
                handle = original_open(path, *args, **kwargs)

                class FailingWrite:
                    def __enter__(self):
                        return self

                    def __exit__(self, *exc):
                        handle.close()

                    def fileno(self):
                        return handle.fileno()

                    def write(self, content):
                        if failure == "pid_partial":
                            handle.write(content[:2])
                            handle.flush()
                        elif failure == "pid_foreign":
                            handle.write("foreign")
                            handle.flush()
                        elif failure in ("pid_foreign_inode", "pid_foreign_directory"):
                            if failure == "pid_foreign_directory":
                                lock.rename(root / "moved_lock")
                                lock.mkdir()
                            else:
                                path.unlink()
                            with original_open(path, "x", encoding="ascii") as foreign:
                                foreign.write("foreign")
                        raise OSError(errno.ENOSPC, "mock disk full")

                return FailingWrite()

            def fake_run(argv, **kwargs):
                calls.append((argv, kwargs))
                self.assertEqual(kwargs["timeout"], 20)
                if argv[0] == "git":
                    self.assertIn("--local", argv)
                    return subprocess.CompletedProcess(argv, 0 if profile else 1, profile, "")
                if argv[0] == "bash":
                    self.assertNotIn("--delete", argv)
                    return subprocess.CompletedProcess(argv, capacity, "capacity mock", "")
                self.assertEqual(argv[0], "/usr/bin/osascript")
                self.assertEqual(argv[-1], override if override is not None else profile)
                phase = argv[-2]
                if failure == "inspect_error" or (failure == "ensure_error" and phase == "ensure"):
                    return subprocess.CompletedProcess(argv, 1, "", "mock native error")
                if failure == "timeout" and phase == "ensure":
                    raise subprocess.TimeoutExpired(argv, 20)
                if phase == "ensure":
                    self.assertEqual((lock / "pid").read_text().strip(), str(os.getpid()))
                    if failure == "term":
                        os.kill(os.getpid(), signal.SIGTERM)
                    if failure == "replaced":
                        (lock / "pid").write_text("foreign")
                    if failure == "replaced_prefix":
                        (lock / "pid").write_text(str(os.getpid())[:1])
                    result = ensure
                else:
                    result = status
                    if inspect:
                        self.assertFalse(lock.exists())
                payload = {"invalid_json": "{", "invalid_status": '{"status":"unexpected"}',
                           "missing_status": "{}", "invalid_payload": "[]"}.get(
                               failure, json.dumps({"status": result}))
                return subprocess.CompletedProcess(argv, 0, payload, "")

            stdout, stderr = io.StringIO(), io.StringIO()
            argv = [str(script)] + (["--inspect"] if inspect else []) + (["--report"] if report else [])
            if override is not None:
                argv += ["--profile", override]
            with patch.object(sys, "argv", argv), \
                    patch("subprocess.run", side_effect=fake_run), \
                    patch.object(Path, "open", failing_pid_open), \
                    contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                try:
                    runpy.run_path(str(script), run_name="__main__")
                except SystemExit as exc:
                    code = exc.code or 0
                else:
                    code = 0
            self.assertEqual(state.read_text(), '{"didArrive": true, "automationBlocked": true}')
            foreign_lock = busy or failure in {"replaced", "replaced_prefix", "pid_foreign", "pid_foreign_inode", "pid_foreign_directory"}
            if foreign_lock:
                self.assertEqual((lock / "pid").read_text(), str(os.getpid())[:1] if failure == "replaced_prefix" else "foreign")
            else:
                self.assertFalse(lock.exists())
            self.assertEqual(sorted(p.name for p in logs.iterdir()),
                             sorted(["presence_state.json"] + ([".punch_104.lock"] if foreign_lock else [])))
            native = [c for c, _ in calls if c[0] == "/usr/bin/osascript"]
            self.assertLessEqual(len(native), 2)
            return code, stdout.getvalue(), stderr.getvalue(), calls

    def test_missing_and_other_profile_restore_one(self):
        for status in ("missing", "profile_missing"):
            with self.subTest(status=status):
                code, out, _, calls = self.invoke(status=status)
                self.assertEqual(code, 0)
                self.assertIn("created", out)
                self.assertEqual([c[-2] for c, _ in calls if c[0] == "/usr/bin/osascript"], ["inspect", "ensure"])

    def test_quiet_noop(self):
        for status in ("existing", "closed"):
            self.assertEqual(self.invoke(status=status)[:3], (0, "", ""))
        self.assertEqual(self.invoke(profile="")[:3], (0, "", ""))
        self.assertEqual(self.invoke(busy=True)[:3], (0, "", ""))
        self.assertEqual(self.invoke(ensure="existing")[:3], (0, "", ""))

    def test_ambiguity_and_capacity_fail_closed(self):
        for opts in ({"status": "ambiguous"}, {"capacity": 2}):
            code, _, err, calls = self.invoke(**opts)
            self.assertNotEqual(code, 0)
            self.assertIn("chrome_home", err)
            self.assertEqual(sum(c[0] == "/usr/bin/osascript" for c, _ in calls), 1)

    def test_native_errors_timeout_signals_and_foreign_lock(self):
        for failure in ("inspect_error", "ensure_error", "timeout", "term"):
            with self.subTest(failure=failure):
                code, _, err, _ = self.invoke(failure=failure)
                self.assertNotEqual(code, 0)
                self.assertIn("chrome_home", err)
        self.invoke(failure="replaced")
        self.invoke(failure="replaced_prefix")

    def test_invalid_native_payload_fails_before_lock_or_capacity(self):
        for failure in ("invalid_json", "invalid_status", "missing_status", "invalid_payload"):
            with self.subTest(failure=failure):
                code, _, err, calls = self.invoke(failure=failure)
                self.assertEqual(code, 1)
                self.assertIn("chrome_home", err)
                self.assertFalse(any(c[0] == "bash" for c, _ in calls))
                self.assertEqual(sum(c[0] == "/usr/bin/osascript" for c, _ in calls), 1)

    def test_inspect_never_writes_or_runs_capacity(self):
        code, out, _, calls = self.invoke(inspect=True)
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["status"], "missing")
        self.assertFalse(any(c[0] == "bash" for c, _ in calls))

    def test_pid_enospc_cleans_only_owned_partial_lock(self):
        for failure in ("pid_absent", "pid_empty", "pid_partial", "pid_foreign", "pid_foreign_inode", "pid_foreign_directory"):
            with self.subTest(failure=failure):
                code, _, err, calls = self.invoke(failure=failure)
                self.assertEqual(code, 1)
                self.assertIn("chrome_home command_error", err)
                self.assertFalse(any(c[0] == "bash" for c, _ in calls))
                self.assertEqual(sum(c[0] == "/usr/bin/osascript" for c, _ in calls), 1)

    def test_report_has_specific_status_and_disabled_is_silent(self):
        for opts, expected in (({"status": "existing"}, "existing"),
                               ({"status": "closed"}, "chrome_closed"),
                               ({"busy": True}, "busy"),
                               ({"ensure": "profile_unavailable"}, "profile_unavailable")):
            self.assertIn("chrome_home " + expected, self.invoke(report=True, **opts)[1])
        self.assertEqual(self.invoke(profile="", report=True)[:3], (0, "", ""))

    def test_profile_override_works_without_config_and_never_calls_git(self):
        for inspect in (True, False):
            code, out, _, calls = self.invoke(profile="", override="測試工作", status="existing", inspect=inspect)
            self.assertEqual(code, 0)
            self.assertFalse(any(c[0] == "git" for c, _ in calls))
            if inspect:
                self.assertEqual(json.loads(out)["status"], "existing")

    def test_real_child_reaped_before_unlock_on_timeout_and_term(self):
        # 真正執行 helper 入口與 subprocess.run；僅將 native 可執行檔替換為自建 fixture。
        for mode in ("timeout", "term"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                scripts = root / "scripts"
                scripts.mkdir()
                (root / "logs").mkdir()
                (scripts / HELPER.name).write_bytes(HELPER.read_bytes())
                child = root / "native.py"
                child.write_text("import os,signal,time\nfrom pathlib import Path\n"
                                 "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
                                 "Path(__file__).with_suffix('.pid').write_text(str(os.getpid()))\n"
                                 + ("os.kill(os.getppid(), signal.SIGTERM)\n" if mode == "term" else "")
                                 + "time.sleep(10)\n")
                driver = root / "driver.py"
                driver.write_text('''import json, os, runpy, subprocess, sys
from pathlib import Path
from unittest.mock import patch
root = Path(__file__).parent
original_run = subprocess.run
original_rmdir = Path.rmdir
def fake_run(argv, **kwargs):
    if argv[0] == 'git': return subprocess.CompletedProcess(argv, 0, '測試工作', '')
    if argv[0] == 'bash': return subprocess.CompletedProcess(argv, 0, '', '')
    if argv[-2] == 'inspect': return subprocess.CompletedProcess(argv, 0, '{"status":"missing"}', '')
    kwargs['timeout'] = 0.3
    return original_run([sys.executable, '-B', str(root / 'native.py')], **kwargs)
def checked_rmdir(path):
    if path.name == '.punch_104.lock':
        pid = int((root / 'native.pid').read_text())
        try: os.kill(pid, 0)
        except ProcessLookupError: pass
        else: raise AssertionError('native子程序仍活著，不可解鎖')
        (root / 'reaped_before_unlock').write_text('yes')
    return original_rmdir(path)
sys.argv = [str(root / 'scripts/ensure_chrome_home.py')]
with patch('subprocess.run', side_effect=fake_run), patch.object(Path, 'rmdir', checked_rmdir):
    runpy.run_path(sys.argv[0], run_name='__main__')
''')
                result = subprocess.run([sys.executable, "-B", str(driver)],
                                        capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("timeout" if mode == "timeout" else "terminated", result.stderr)
                self.assertEqual((root / "reaped_before_unlock").read_text(), "yes")
                self.assertFalse((root / "logs/.punch_104.lock").exists())


class GuardTests(unittest.TestCase):
    def test_weekend_skipdate_blocked_completed_and_error_continuation(self):
        for case in ("weekend", "skipdate", "blocked", "completed", "helper_error", "missing_helper"):
            with self.subTest(case=case), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                scripts = root / "scripts"
                scripts.mkdir()
                (root / "logs").mkdir()
                (scripts / "ensure_workday_monitor.sh").write_bytes((ROOT / "scripts/ensure_workday_monitor.sh").read_bytes())
                (scripts / "ensure_chrome_home.py").write_text(
                    "from pathlib import Path\nimport sys\n"
                    "p=Path(__file__).parents[1]/'home_calls'\n"
                    "p.write_text(p.read_text()+'home\\n' if p.exists() else 'home\\n')\n"
                    + ("sys.exit(1)\n" if case == "helper_error" else "print('chrome_home created')\n"))
                if case == "missing_helper":
                    (scripts / "ensure_chrome_home.py").unlink()
                fixtures = {"is_skip_date.sh": "exit " + ("0" if case == "skipdate" else "1"),
                            "stop_mismatched_presence_monitor.sh": "exit 0",
                            "cleanup_logs.sh": "exit 0",
                            "start_arrive_monitor.sh": "echo unsafe >> \"$PROJECT_TEST_ROOT/monitor\"",
                            "start_leave_monitor.sh": "echo unsafe >> \"$PROJECT_TEST_ROOT/monitor\"",
                            "pgrep.sh": "exit 1", "pkill.sh": "exit 99"}
                for name, body in fixtures.items():
                    (scripts / name).write_text("#!/bin/bash\n" + body + "\n")
                    (scripts / name).chmod(0o755)
                (scripts / "timecard_block.py").write_text(
                    "def block_reason(*args): return " + ("'mock_block'" if case == "blocked" else "None"))
                state = root / "logs/presence_state.json"
                state.write_text(json.dumps({"date": "2026-11-23", "didArrive": True, "didLeave": True}))
                before = state.read_bytes()
                env = dict(os.environ, WEEKDAY="6" if case == "weekend" else "1",
                           TODAY="2026-11-23", CURRENT_MINUTES="600", PROJECT_TEST_ROOT=tmp,
                           PRESENCE_PGREP_BIN=str(scripts / "pgrep.sh"),
                           PRESENCE_PKILL_BIN=str(scripts / "pkill.sh"), PYTHONDONTWRITEBYTECODE="1")
                result = subprocess.run(["bash", str(scripts / "ensure_workday_monitor.sh")], env=env,
                                        capture_output=True, text=True, timeout=20)
                self.assertEqual(result.returncode, 0, result.stderr)
                if case == "missing_helper":
                    self.assertFalse((root / "home_calls").exists())
                else:
                    self.assertEqual((root / "home_calls").read_text(), "home\n")
                self.assertFalse((root / "monitor").exists())
                self.assertEqual(state.read_bytes(), before)
                log = (root / "logs/workday_guard.log").read_text()
                self.assertIn("skip ", log)
                if case == "missing_helper":
                    self.assertNotIn("chrome_home", log)
                    self.assertNotIn("can't open file", log)
                if case == "helper_error":
                    self.assertIn("already_completed", log)


if __name__ == "__main__":
    unittest.main()
