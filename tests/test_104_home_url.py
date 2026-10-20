"""執行正式 AppleScript 網址條件；不連線 Chrome 或執行打卡。"""
import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class HomeURLTest(unittest.TestCase):
    def test_home_redirect_and_other_modules(self):
        conditions = []
        for name in ['inspect_104_dom.sh', 'punch_104_chrome.sh']:
            for line in (ROOT/'scripts'/name).read_text().splitlines():
                if "-e 'if " not in line or 'https://pro.104.com.tw/psc2' not in line:
                    continue
                # 每個實際 guard 的所屬腳本須啟用大小寫敏感比較。
                prefix = (ROOT/'scripts'/name).read_text().split(line, 1)[0]
                self.assertGreater(prefix.rfind("-e 'considering case'"), prefix.rfind("-e 'end considering'"))
                condition = line.split("-e 'if ", 1)[1].split(' then', 1)[0]
                condition = re.sub(r'^\(id of t as text\) is .*? and ', '', condition)
                conditions.append(condition.replace('URL of t', 'tabUrl'))
        self.assertEqual(len(conditions), 5)
        cases = {
            'https://pro.104.com.tw/psc2': True,
            'https://pro.104.com.tw/psc2/': True,
            'https://pro.104.com.tw/psc2?m=b': True,
            'https://pro.104.com.tw/psc2/?m=b': True,
            'https://pro.104.com.tw/psc2?m=leave': False,
            'https://pro.104.com.tw/psc2?m=B': False,
            'https://pro.104.com.tw/psc2?M=b': False,
            'https://pro.104.com.tw/psc2/?M=B': False,
            'https://pro.104.com.tw/psc2?m=b&other=1': False,
            'https://pro.104.com.tw/psc2/leave': False,
            'https://pro.104.com.tw/psc2.evil': False,
            'https://pro.104.com.tw.evil/psc2?m=b': False,
        }
        script = []
        expected = []
        for condition in conditions:
            for url, allowed in cases.items():
                script += ['set tabUrl to "'+url+'"', 'set end of results to ('+condition+')']
                expected.append('true' if allowed else 'false')
        result = subprocess.run(['/usr/bin/osascript', '-e', 'considering case\nset results to {}\n'+'\n'.join(script)+'\nreturn results\nend considering'], capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip().split(', '), expected)


if __name__ == '__main__':
    unittest.main()
