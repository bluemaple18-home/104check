"""直接執行共用正式網址政策；不連線Chrome或提交打卡。"""
import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class HomeURLTest(unittest.TestCase):
    def test_reload_uses_canonical_home_without_repeating_query(self):
        source = (ROOT/'scripts/punch_104_chrome.sh').read_text()
        function = source.split('calendar_snapshot() {', 1)[1].split('\n}', 1)[0]
        harness = '''SCRIPT_DIR="$1"
CALENDAR_JS_FILE=/dev/null
TARGET_TAB_ID=123
osascript() { printf '%s\\n' "$@"; }
calendar_snapshot() {'''+function+'''\n}
calendar_snapshot "$2"
'''
        for reload in ('true', 'false'):
            args = subprocess.run(['/bin/bash', '-c', harness, 'fixture', str(ROOT/'scripts'), reload],
                                  capture_output=True, text=True, check=True).stdout.splitlines()
            navigation = next(line for line in args if 'then set URL of t' in line)
            for original in ('https://pro.104.com.tw/psc2?m=b', 'https://pro.104.com.tw/psc2?m=b&m=b'):
                # 僅將Chrome物件替換成record，真正執行產出的AppleScript條件與目的地。
                script = '\n'.join(['set tabUrl to "'+original+'"',
                    'set t to {destination:"'+original+'"}',
                    navigation.replace('URL of t', 'destination of t'), 'return destination of t'])
                result = subprocess.run(['/usr/bin/osascript', '-e', script],
                                        capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(),
                                 'https://pro.104.com.tw/psc2' if reload == 'true' else original)

    def test_home_redirect_and_other_modules(self):
        cases = {
            'https://pro.104.com.tw/psc2': True,
            'https://pro.104.com.tw/psc2/': True,
            'https://pro.104.com.tw/psc2?m=b': True,
            'https://pro.104.com.tw/psc2/?m=b': True,
            'https://pro.104.com.tw/psc2?m=b&m=b': True,
            'https://pro.104.com.tw/psc2/?m=b&m=b&m=b': True,
            'https://pro.104.com.tw/psc2?m=leave': False,
            'https://pro.104.com.tw/psc2?m=B': False,
            'https://pro.104.com.tw/psc2?M=b': False,
            'https://pro.104.com.tw/psc2/?M=B': False,
            'https://pro.104.com.tw/psc2?m=b&other=1': False,
            'https://pro.104.com.tw/psc2?m=b&m=leave': False,
            'https://pro.104.com.tw/psc2?m=b&': False,
            'https://pro.104.com.tw/psc2?&m=b': False,
            'https://pro.104.com.tw/psc2?': False,
            'https://pro.104.com.tw/psc2#leave': False,
            'https://pro.104.com.tw/psc2?m=b#leave': False,
            'https://pro.104.com.tw/psc2/leave': False,
            'https://pro.104.com.tw/psc2.evil': False,
            'https://pro.104.com.tw.evil/psc2?m=b': False,
            'http://pro.104.com.tw/psc2': False,
        }
        guards = []
        for name in ['inspect_104_dom.sh', 'punch_104_chrome.sh', 'check_104_session.sh']:
            source = (ROOT/'scripts'/name).read_text()
            self.assertIn('104_home.applescript', source)
            self.assertNotIn('tabUrl starts with "https://pro.104.com.tw/"', source)
            for line in source.splitlines():
                if "-e 'if " not in line or 'isHomeURL(' not in line:
                    continue
                call = re.search(r'my isHomeURL\((?:URL of (?:t|candidateTab)|tabUrl)\)', line)
                self.assertIsNotNone(call, line)
                guards.append(re.sub(r'URL of (?:t|candidateTab)', 'tabUrl', call.group()))
        # 各個真實guard共用同一函式，不只測孤立的新函式。
        self.assertEqual(len(guards), 7)
        script = [(ROOT/'scripts/104_home.applescript').read_text(), 'set results to {}']
        expected = []
        for guard in guards:
            for url, allowed in cases.items():
                script += ['set tabUrl to "'+url+'"', 'set end of results to ('+guard+')']
                expected.append(str(allowed).lower())
        script.append('return results')
        result = subprocess.run(['/usr/bin/osascript', '-e', '\n'.join(script)], capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip().split(', '), expected)


class BlockPolicyTest(unittest.TestCase):
    def test_retry_budget_scope_and_unknown(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("timecard_block", ROOT / "scripts/timecard_block.py")
        policy = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(policy)
        for event in ("arrive", "leave"):
            scope = event.capitalize()
            other = "leave" if event == "arrive" else "arrive"
            for count in (None, 0, 1, 2, 3, 4, True, "bad"):
                state = {"date": "2026-11-02", "automationBlocked"+scope+"Reason": "home_tab_unavailable"}
                if count is not None:
                    state["preClickFailureCount"+scope] = count
                expected = "" if type(count) is int and count in (1, 2) else "home_tab_unavailable"
                self.assertEqual(policy.block_reason(state, "2026-11-02", event), expected)
                self.assertEqual(policy.block_reason(state, "2026-11-02", other), "")
                state["punchOutcomeUnknown"+scope] = True
                self.assertTrue(policy.block_reason(state, "2026-11-02", event))
                self.assertEqual(policy.block_reason(state, "2026-11-03", event), "")
            state = {"date": "2026-11-02", "automationBlockedReason": "page_contract_broken", "preClickFailureCount"+scope: 1}
            self.assertEqual(policy.block_reason(state, "2026-11-02", event), "page_contract_broken")


if __name__ == '__main__':
    unittest.main()
