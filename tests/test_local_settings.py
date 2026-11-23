"""真正入口的本機設定契約；所有副作用只落在暫存副本與 mock。"""
import json
import os
import plistlib
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class LocalSettingsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="104-local-")
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.root = self.base / "project with spaces"
        self.root.mkdir()
        shutil.copytree(ROOT / "scripts", self.root / "scripts")
        shutil.copytree(ROOT / "config", self.root / "config")
        shutil.copy(ROOT / ".gitignore", self.root / ".gitignore")
        self.bin = self.base / "bin"
        self.bin.mkdir()
        self.cwd = self.base / "other cwd"
        self.cwd.mkdir()
        self.calls = self.base / "calls.jsonl"
        self.home = self.base / "home"
        self.home.mkdir()
        self.env = {k: v for k, v in os.environ.items() if not (
            k.startswith(("GIT_", "PRESENCE_")) or k in {
                "TARGET_BEACON_NAME", "SKIP_DATES_PATH", "TODAY", "CURRENT_MINUTES",
                "CAPACITY_GUARD_SCRIPT", "CHECKIN_HOUR", "CHECKIN_MINUTE",
                "START_INTERVAL_SECONDS", "ARRIVE_TIMEOUT_MINUTES", "ARRIVE_START", "ARRIVE_CUTOFF"
            })}
        self.env.update(PATH=f"{self.bin}:/usr/bin:/bin:/usr/sbin:/sbin", HOME=str(self.home),
                        GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
                        TODAY="2031-02-03", CURRENT_MINUTES="570", CALLS=str(self.calls))
        self.mock("pgrep", "raise SystemExit(1)\n")
        self.env["PRESENCE_PGREP_BIN"] = str(self.bin / "pgrep")
        self.mock("open", "with open(os.environ['CALLS'], 'a') as f: f.write(json.dumps(sys.argv[1:]) + '\\n')\n")
        guard = self.root / "scripts" / "capacity_mock.sh"
        guard.write_text("#!/bin/sh\nexit 0\n")
        self.env["CAPACITY_GUARD_SCRIPT"] = str(guard)

    def mock(self, name, body):
        path = self.bin / name
        path.write_text(f"#!{sys.executable}\nimport json, os, sys\n" + body)
        path.chmod(0o755)
        return path

    def run_cmd(self, args, expected=0):
        result = subprocess.run(args, cwd=self.cwd, env=self.env, capture_output=True, text=True, timeout=20)
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        return result

    def git(self, *args):
        return self.run_cmd(["git", "-C", str(self.root), *args])

    def repo(self):
        self.git("init", "-q")

    def entry(self, name, *args, expected=0):
        return self.run_cmd(["bash", str(self.root / "scripts" / name), *args], expected)

    def records(self):
        return [json.loads(row) for row in self.calls.read_text().splitlines()]

    def assert_targets(self, target):
        for kind in ("arrive", "leave"):
            with self.subTest(entry=kind, target=target):
                shutil.rmtree(self.root / "logs", ignore_errors=True)
                self.calls.write_text("")
                self.entry(f"start_{kind}_monitor.sh")
                calls = self.records()
                self.assertEqual(len(calls), 1)
                argv = calls[0]
                self.assertEqual(argv[0], str(self.root / "PresenceNative.app"))
                self.assertEqual(argv[argv.index("--target") + 1], target)

    def test_target_local_entry(self):
        self.repo()
        self.git("config", "--local", "presence.targetName", "Synthetic Local Beacon")
        self.assert_targets("Synthetic Local Beacon")

    def test_target_precedence_and_fallbacks(self):
        self.assert_targets("ExampleBeacon")
        self.repo()
        self.assert_targets("ExampleBeacon")
        self.git("config", "--local", "presence.targetName", "")
        self.env["TARGET_BEACON_NAME"] = ""
        self.assert_targets("ExampleBeacon")
        self.git("config", "--local", "presence.targetName", "Synthetic Local Beacon")
        self.assert_targets("Synthetic Local Beacon")
        self.env["TARGET_BEACON_NAME"] = "Synthetic Env Beacon"
        self.assert_targets("Synthetic Env Beacon")

    def test_skip_dates_precedence_and_fallbacks(self):
        default = self.root / "config" / "skip_dates.txt"
        default.write_text("2031-02-03 tracked\n")
        local = self.root / "config" / "synthetic local dates.txt"
        local.write_text("2031-02-04 local\n")
        override = self.base / "env dates.txt"
        override.write_text("2031-02-05 env\n")

        def check(day, reason):
            result = self.entry("is_skip_date.sh", day)
            self.assertIn(f"date={day} reason={reason}", result.stdout)
            self.entry("is_skip_date.sh", "2031-02-06", expected=1)

        check("2031-02-03", "tracked")
        self.repo()
        check("2031-02-03", "tracked")
        self.git("config", "--local", "presence.skipDatesPath", "")
        self.env["SKIP_DATES_PATH"] = ""
        check("2031-02-03", "tracked")
        self.git("config", "--local", "presence.skipDatesPath", str(local))
        check("2031-02-04", "local")
        self.entry("is_skip_date.sh", "2031-02-03", expected=1)
        self.env["SKIP_DATES_PATH"] = str(override)
        check("2031-02-05", "env")
        self.entry("is_skip_date.sh", "2031-02-04", expected=1)

    def test_all_label_entries_manage_existing_label(self):
        # 沿用既有 plist 測試的副本替換接縫；mock 模擬既有 loaded label。
        loaded = self.base / "loaded.json"
        self.env["LOADED"] = str(loaded)
        launchctl = self.mock("launchctl", """
import plistlib
from pathlib import Path
args = sys.argv[1:]
with open(os.environ['CALLS'], 'a') as f: f.write(json.dumps(args) + '\\n')
path = Path(os.environ['LOADED'])
labels = json.loads(path.read_text())
if args[0] in ('bootout', 'bootstrap'):
    data = plistlib.loads(Path(args[2]).read_bytes())
    label = data['Label']
    assert Path(args[2]).name == label + '.plist'
    if args[0] == 'bootout':
        assert label in labels
        labels.remove(label)
    else:
        assert label not in labels
        labels.append(label)
else:
    assert args[0] == 'enable' and args[1].split('/', 2)[2] in labels
path.write_text(json.dumps(labels))
"""
        )
        for path in (self.root / "scripts").glob("*_launch_agent.sh"):
            source = path.read_text()
            self.assertEqual(source.count("/bin/launchctl"), 3 if path.name.startswith("install_") else 1)
            path.write_text(source.replace("/bin/launchctl", shlex.quote(str(launchctl))))
        agents = self.home / "Library" / "LaunchAgents"
        agents.mkdir(parents=True)
        cases = ("arrive_monitor", "leave_monitor", "session_check", "workday_guard")
        baseline = {}
        # 無 repo、無設定、空設定、空 env、local、env 的八個入口均實際執行。
        for scenario in ("no_repo", "unset", "empty", "local", "env"):
            if scenario == "unset":
                self.repo()
            if scenario == "empty":
                self.git("config", "--local", "presence.launchLabelPrefix", "")
                self.env["PRESENCE_LAUNCH_LABEL_PREFIX"] = ""
            if scenario in ("local", "env"):
                self.git("config", "--local", "presence.launchLabelPrefix", "org.synthetic.local")
            if scenario == "env":
                self.env["PRESENCE_LAUNCH_LABEL_PREFIX"] = "org.synthetic.env"
            prefix = {"local": "org.synthetic.local", "env": "org.synthetic.env"}.get(scenario, "com.example.104check")
            for entry in cases:
                with self.subTest(scenario=scenario, entry=entry):
                    label = f"{prefix}.{entry.replace('_', '-')}"
                    path = agents / f"{label}.plist"
                    sentinel = agents / "org.synthetic.untouched.plist"
                    sentinel.write_bytes(b"untouched")
                    path.write_bytes(plistlib.dumps({"Label": label, "Sentinel": "existing"}))
                    loaded.write_text(json.dumps([label, "org.synthetic.untouched"]))
                    self.calls.write_text("")
                    self.entry(f"install_{entry}_launch_agent.sh")
                    data = plistlib.loads(path.read_bytes())
                    self.assertEqual(data.pop("Label"), label)
                    if scenario == "no_repo":
                        baseline[entry] = data
                    self.assertEqual(data, baseline[entry])
                    self.assertEqual(data["WorkingDirectory"], str(self.root))
                    wrapper = {"session_check": "check_104_session.sh", "workday_guard": "ensure_workday_monitor.sh"}.get(entry, f"run_{entry}_once.sh")
                    self.assertEqual(data["ProgramArguments"], [str(self.root / "scripts" / wrapper)])
                    domain = f"gui/{os.getuid()}"
                    self.assertEqual(self.records(), [["bootout", domain, str(path)], ["bootstrap", domain, str(path)], ["enable", f"{domain}/{label}"]])
                    self.entry(f"uninstall_{entry}_launch_agent.sh")
                    self.assertEqual(self.records()[-1], ["bootout", domain, str(path)])
                    self.assertFalse(path.exists())
                    self.assertEqual(json.loads(loaded.read_text()), ["org.synthetic.untouched"])
                    self.assertEqual(sentinel.read_bytes(), b"untouched")

    def test_probe_config_entries(self):
        # 所有裝置探測出口皆立即回傳空結果，不觸及真實網路或 Bluetooth。
        for name in ("dscacheutil", "ping", "dns-sd", "arp", "system_profiler"):
            self.mock(name, "raise SystemExit(1)\n")
        config_dir = self.root / "config"
        local = config_dir / "devices.local.json"
        override = self.base / "explicit devices.json"

        def config(path, identifier):
            path.write_text(json.dumps({"targets": [{"id": identifier, "names": ["synthetic.invalid"]}]}))

        config(config_dir / "devices.example.json", "example")
        config(override, "override")

        def probe(expected, *args):
            log = self.base / "probe log.jsonl"
            result = self.run_cmd([sys.executable, str(self.root / "scripts" / "probe_presence.py"), "--log", str(log), *args])
            record = json.loads(result.stdout)
            self.assertEqual(record["targets"][0]["id"], expected)
            self.assertFalse(record["targets"][0]["present"])
            self.assertEqual(json.loads(log.read_text().splitlines()[-1]), record)

        probe("example")
        config(local, "local")
        probe("local")
        probe("override", "--config", str(override))
        local.unlink()
        probe("example")
        probe("override", "--config", str(override))

    def test_local_files_are_ignored(self):
        self.repo()
        names = ("config/devices.local.json", "config/skip_dates.local.txt")
        for name in names:
            (self.root / name).write_text("synthetic local value\n")
            self.assertEqual(self.git("check-ignore", "--", name).stdout.strip(), name)
        status = self.git("status", "--porcelain", "--untracked-files=all").stdout
        for name in names:
            self.assertNotIn(name, status)


if __name__ == "__main__":
    unittest.main()
