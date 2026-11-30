"""渲染正式安裝腳本；只替換副本中的 launchctl，禁止接觸真實排程。"""
import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class LaunchAgentWeekdayTests(unittest.TestCase):
    def test_workdays_and_existing_times(self):
        cases = {
            "arrive_monitor": ("arrive-monitor", [(9, 0)]),
            "leave_monitor": ("leave-monitor", [(19, 10)]),
            "session_check": ("session-check", [(9, 5), (17, 50)]),
        }
        for entry, (label, times) in cases.items():
            with self.subTest(entry=entry), tempfile.TemporaryDirectory(prefix="104-plist-") as folder:
                root = Path(folder)
                scripts = root / "scripts"
                scripts.mkdir()
                home = root / "home"
                home.mkdir()
                # chmod 的目標亦限制在副本；不啟動 App、不送通知。
                for source in (ROOT / "scripts").glob("*.sh"):
                    shutil.copy(source, scripts / source.name)
                launchctl = root / "launchctl"
                launchctl.write_text('#!/bin/sh\nprintf "%s\\n" "$1" >> "$CALLS"\n')
                launchctl.chmod(0o755)
                installer = scripts / f"install_{entry}_launch_agent.sh"
                original = installer.read_text()
                self.assertEqual(original.count("/bin/launchctl"), 3)
                isolated = original.replace("/bin/launchctl", str(launchctl))
                self.assertNotRegex(isolated.replace(str(launchctl), ""), r"\blaunchctl\b")
                installer.write_text(isolated)
                calls = root / "calls"
                env = dict(os.environ, HOME=str(home), CALLS=str(calls), CHECKIN_HOUR="9", CHECKIN_MINUTE="0")
                result = subprocess.run(["bash", str(installer)], env=env, capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 0, result.stderr)
                path = home / f"Library/LaunchAgents/com.example.104check.{label}.plist"
                data = plistlib.loads(path.read_bytes())
                intervals = data["StartCalendarInterval"]
                # launchd.plist(5)：0 與 7 為週日，因此工作日是 1..5。
                self.assertEqual(sorted((x["Weekday"], x["Hour"], x["Minute"]) for x in intervals),
                                 sorted((day, hour, minute) for day in range(1, 6) for hour, minute in times))
                wrapper = "check_104_session.sh" if entry == "session_check" else f"run_{entry}_once.sh"
                self.assertEqual(data["ProgramArguments"], [str(scripts / wrapper)])
                self.assertEqual(data["WorkingDirectory"], str(root))
                self.assertEqual(calls.read_text().splitlines(), ["bootout", "bootstrap", "enable"])


if __name__ == "__main__":
    unittest.main()
