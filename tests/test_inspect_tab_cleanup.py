"""以真實 AppleScript 執行正式清理 handler；僅替換 Chrome 的視窗與關頁命令。"""
import re
import subprocess
import unittest
from pathlib import Path


class InspectionCleanupTest(unittest.TestCase):
    def check_cleanup(self, *, before=False, after=False, active="A", fresh='"101"', stale_tail=False):
        source = (Path(__file__).resolve().parents[1] / "scripts/inspect_104_dom.sh").read_text()
        lines = re.findall(r"^  -e '([^']*)'", source, re.M)
        handler = "\n".join(lines[:lines.index("end closeInspection") + 1])
        # 外部 seam：其餘條件、錯誤處理、ID 檢查與焦點還原皆執行正式來源。
        handler = handler.replace('tell application "Google Chrome"', 'using terms from application "Google Chrome"')
        handler = handler.replace("end tell", "end using terms from")
        handler = handler.replace("set w to window id windowID", "set w to fixtureWindow")
        handler = handler.replace("close (tab id candidateID of w)", "my simulateClose(candidateID)")
        script = f'''
global fixtureWindow
using terms from application "Google Chrome"
set fixtureWindow to {{tabs: {{{{id:"A", URL:"home"}}, {{id:"B", URL:"leave"}}, {{id:"101", URL:"marker"}}}}, active tab:{{id:"{active}"}}, active tab index:{dict(A=1, B=2)[active] if active in ("A", "B") else 3}}}
end using terms from
{handler}
on simulateClose(candidateID)
global fixtureWindow
if {str(before).lower()} then error "close-before-effect" number 901
using terms from application "Google Chrome"
set remaining to {{}}
repeat with candidate in tabs of fixtureWindow
if (id of candidate as text) is not candidateID then set end of remaining to contents of candidate
end repeat
if {str(stale_tail).lower()} then set end of remaining to missing value
set tabs of fixtureWindow to remaining
end using terms from
if {str(after).lower()} then error "close-after-effect" number -1719
return true
end simulateClose
try
closeInspection("window", {fresh}, "marker", "A")
set verdict to "ok"
on error msg number n
set verdict to n as text
end try
using terms from application "Google Chrome"
return {{verdict, count of tabs of fixtureWindow, active tab index of fixtureWindow}}
end using terms from
'''
        # 字典名詞換成 fixture record 欄位，完全不連線 Chrome。
        script = script.replace('using terms from application "Google Chrome"', '').replace('end using terms from', '')
        for original, replacement in [("active tab index", "activeIndex"), ("active tab", "activeTab"), ("tabs", "tabItems"), ("id", "tabID"), ("URL", "tabURL")]:
            script = re.sub(r"\b" + original + r"\b", replacement, script)
        script = script.replace("tab restoreIndex of w", "item restoreIndex of tabItems of w")
        result = subprocess.run(["/usr/bin/osascript", "-e", script], text=True, capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def test_error_after_close_is_success_only_if_id_is_absent(self):
        self.assertEqual(self.check_cleanup(after=True), "ok, 2, 1")

    def test_error_before_close_is_not_swallowed(self):
        self.assertEqual(self.check_cleanup(before=True), "901, 3, 1")

    def test_user_selected_other_tab_is_preserved(self):
        self.assertEqual(self.check_cleanup(active="B"), "ok, 2, 2")

    def test_active_inspection_restores_original_tab(self):
        self.assertEqual(self.check_cleanup(active="101"), "ok, 2, 1")

    def test_restoration_stops_before_invalid_closed_tab_tail(self):
        # 模擬 Chrome 關頁後仍提供舊 count，尾端索引已失效。
        self.assertEqual(self.check_cleanup(active="101", stale_tail=True), "ok, 3, 1")

    def test_id_resolution_failure_can_close_by_owned_marker(self):
        self.assertEqual(self.check_cleanup(fresh="missing value"), "ok, 2, 1")


if __name__ == "__main__":
    unittest.main()
