"""生命週期回歸：只 signal 自建短命 fixture，monitor 的系統出口全部 mock。"""
import json
import contextlib
import io
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]


def executable(path, body):
    path.write_text(body)
    path.chmod(0o755)


class NotificationTests(unittest.TestCase):
    def run_case(self, mode, missing=False):
        with tempfile.TemporaryDirectory(prefix="104-lifecycle-") as folder:
            root = Path(folder)
            (root / "scripts").mkdir()
            (root / "home").mkdir()
            shutil.copy(ROOT / "scripts/report_timecard_status.sh", root / "scripts")
            fixture = root / "fixture"
            executable(fixture, "#!/usr/bin/python3\n" + '''
import os, signal, sys, time
from pathlib import Path
root = Path(os.environ['FIXTURE_ROOT'])
mode = os.environ['FIXTURE_MODE']
local = '--source' not in sys.argv
if not local and mode in ('local', 'missing'):
    sys.exit(1)
role = 'local' if local else 'report'
(root / (role + '.pid')).write_text(str(os.getpid()))
if not local:
    child = os.fork()
    if child == 0:
        if mode in ('escaped', 'leader_gone'):
            os.setsid()
        else:
            fd = os.open(os.devnull, os.O_WRONLY)
            os.dup2(fd, 1); os.dup2(fd, 2); os.close(fd)
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        (root / 'child.pid').write_text(str(os.getpid()))
        end = time.monotonic() + 15
        while time.monotonic() < end:
            (root / 'heartbeat').write_text(str(time.monotonic()))
            time.sleep(.04)
        os._exit(0)
    while not (root / 'child.pid').exists():
        time.sleep(.01)
    if mode == 'leader_gone':
        sys.exit(0)
    if mode == 'samegroup':
        time.sleep(15)
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
if local and mode not in ('local', 'missing'):
    sys.exit(0)
time.sleep(15)
''')
            env = dict(os.environ, HOME=str(root / "home"), FIXTURE_ROOT=str(root),
                       FIXTURE_MODE=mode, TIMECARD_REPORT_TIMEOUT_SECONDS="1",
                       TIMECARD_REPORT_BIN=str(root / "absent" if missing else fixture),
                       TIMECARD_LOCAL_NOTIFY_BIN=str(fixture), TIMECARD_DISPLAY_TIME="test")
            start = time.monotonic()
            wrapper = subprocess.Popen(["bash", str(root / "scripts/report_timecard_status.sh")],
                                       env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            try:
                try:
                    output = wrapper.communicate(timeout=9)[0].decode()
                except subprocess.TimeoutExpired:
                    self.fail("wrapper 超過 9 秒，最後 drain／local fallback 仍無界")
                elapsed = time.monotonic() - start
                self.assertLess(elapsed, 8.5)
                self.assertEqual(wrapper.returncode, 0, output)
                self.assertTrue((root / 'local.pid').is_file(), '通知失敗後必須執行本機 fallback')
                record = json.loads((root / "logs/timecard_notify.jsonl").read_text())
                self.assertEqual(record['notify_status'], 'missing_report_bin' if missing else
                                 'report_failed' if mode == 'local' else 'report_timeout', record)
                if mode not in ('local', 'missing'):
                    self.assertIn('report_timeout seconds=1', record['output'])
                if mode in ('escaped', 'leader_gone'):
                    self.assertIn('escaped_descendants_unverified', record['output'])
                else:
                    heartbeat = (root / 'heartbeat').read_text() if (root / 'heartbeat').exists() else None
                    time.sleep(.25)
                    if heartbeat is not None:
                        self.assertEqual(heartbeat, (root / 'heartbeat').read_text(), 'child 持續活動')
                    for name in ('report', 'child', 'local'):
                        self.assert_exited(root / (name + '.pid'))
                print('EVIDENCE notification', mode, 'elapsed=%.3f' % elapsed, flush=True)
            finally:
                # 脫群 child 由測試自行回收；原碼紅燈也必須清掉自建 fixture。
                for name in ('child', 'report', 'local'):
                    path = root / (name + '.pid')
                    if path.exists():
                        try:
                            os.kill(int(path.read_text()), signal.SIGKILL)
                        except ProcessLookupError:
                            pass
                try:
                    wrapper.communicate(timeout=2)
                except subprocess.TimeoutExpired:
                    wrapper.kill()
                    wrapper.communicate(timeout=2)
                for name in ('child', 'report', 'local'):
                    self.assert_exited(root / (name + '.pid'))
                if (root / 'heartbeat').exists():
                    heartbeat = (root / 'heartbeat').read_text()
                    time.sleep(.15)
                    self.assertEqual(heartbeat, (root / 'heartbeat').read_text())

    def assert_exited(self, path):
        if not path.exists():
            return
        pid = int(path.read_text())
        for _ in range(40):
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return
            time.sleep(.05)
        self.fail('自建 child 未退出 pid=%s' % pid)

    def test_samegroup_ignores_term_without_pipe(self):
        self.run_case('samegroup')

    def test_escaped_pipe(self):
        self.run_case('escaped')

    def test_leader_gone(self):
        self.run_case('leader_gone')

    def test_local_fallback(self):
        self.run_case('local')

    def test_missing_report_local_fallback(self):
        self.run_case('missing', missing=True)

    def test_signal_errors_remain_timeout_and_drain_bounded(self):
        source = (ROOT / 'scripts/report_timecard_status.sh').read_text()
        body = source.split('run_bounded_notification() {', 1)[1].split("<<'PY'\n", 1)[1].split('\nPY', 1)[0]
        for error in (ProcessLookupError('gone'), PermissionError('denied')):
            process = mock.Mock(pid=424242)
            process.communicate.side_effect = subprocess.TimeoutExpired('fixture', 1, output=b'partial')
            output = io.StringIO()
            with self.subTest(error=type(error).__name__), \
                    mock.patch.object(sys, 'argv', ['bounded', '1', 'report', 'mock']), \
                    mock.patch('subprocess.Popen', return_value=process), \
                    mock.patch('os.killpg', side_effect=error) as signals, \
                    mock.patch('time.sleep'), contextlib.redirect_stdout(output):
                with self.assertRaises(SystemExit) as exit_result:
                    exec(compile(body, '<bounded-notification>', 'exec'), {})
                self.assertEqual(exit_result.exception.code, 124)
                self.assertEqual([c.args[1] for c in signals.call_args_list], [signal.SIGTERM, signal.SIGKILL])
                for call in process.communicate.call_args_list:
                    self.assertGreater(call.kwargs['timeout'], 0)
                process.stdout.close.assert_called_once()
                self.assertIn('partial', output.getvalue())
                self.assertIn('report_timeout seconds=1', output.getvalue())

    def test_child_exit_124_is_failure(self):
        source = (ROOT / 'scripts/report_timecard_status.sh').read_text()
        body = source.split('run_bounded_notification() {', 1)[1].split("<<'PY'\n", 1)[1].split('\nPY', 1)[0]
        process = mock.Mock(returncode=124)
        process.communicate.return_value = (b'child_failed', None)
        with mock.patch.object(sys, 'argv', ['bounded', '1', 'report', 'mock']), \
                mock.patch('subprocess.Popen', return_value=process), contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaises(SystemExit) as exit_result:
                exec(compile(body, '<bounded-notification>', 'exec'), {})
            self.assertEqual(exit_result.exception.code, 1)


class MonitorTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='104-monitor-mock-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / 'scripts').mkdir()
        (self.root / 'logs').mkdir()
        (self.root / 'bin').mkdir()
        for name in ('stop_mismatched_presence_monitor', 'start_arrive_monitor', 'start_leave_monitor',
                     'run_arrive_monitor_once', 'run_leave_monitor_once', 'ensure_workday_monitor'):
            shutil.copy(ROOT / ('scripts/' + name + '.sh'), self.root / 'scripts')
        shutil.copy(ROOT / 'scripts/timecard_block.py', self.root / 'scripts')
        self.native = self.root / 'PresenceNative.app/Contents/MacOS/presence-native'
        self.native.parent.mkdir(parents=True)
        executable(self.native, '#!/bin/bash\nexit 99\n')
        executable(self.root / 'scripts/is_skip_date.sh', '#!/bin/bash\nexit 1\n')
        executable(self.root / 'scripts/cleanup_logs.sh', '#!/bin/bash\nprintf "guard\\n" >> "$MOCK_CALLS"\n')
        mock = self.root / 'bin/mock'
        executable(mock, '#!/usr/bin/python3\n' + '''
import json, os, sys, time
from pathlib import Path
root = Path(os.environ['MOCK_ROOT'])
path = root / 'mock.json'
s = json.loads(path.read_text())
kind = Path(sys.argv[0]).name
with (root / 'calls').open('a') as f:
    f.write(kind + ' ' + ' '.join(sys.argv[1:]) + '\\n')
if kind in ('open', 'pkill'):
    sys.exit(0 if kind == 'open' else 99)
if kind == 'pgrep':
    if s.get('pgrep_sleep'):
        time.sleep(s['pgrep_sleep'])
    s['queries'] = s.get('queries', 0) + 1
    path.write_text(json.dumps(s))
    status = s.get('pgrep_error', 0) if s['queries'] >= s.get('error_at', 1) else 0
    if status:
        sys.exit(status)
    pids = [p for p in s.get('pids', []) if p not in s.get('gone', [])
            and not (p in s.get('signalled', {}) and time.time()-s['signalled'][p] >= s.get('delay', 0))]
    if pids:
        print('\\n'.join(pids)); sys.exit(0)
    sys.exit(1)
pid = sys.argv[sys.argv.index('-p')+1] if kind == 'ps' else sys.argv[-1]
if kind == 'kill':
    if s.get('signal_failure'):
        if s.get('vanish_first') and pid == '4242':
            s.setdefault('gone', []).append(pid)
            path.write_text(json.dumps(s))
        print('mock signal denied', file=sys.stderr); sys.exit(1)
    s.setdefault('signalled', {})[pid] = time.time()
    path.write_text(json.dumps(s)); sys.exit(0)
# argv 使用剛才成功的 ps 快照；牆鐘到期由下一次 ps 回報程序消失。
# 正式 sysctl 的 ESRCH 會回傳 None，argv fixture 的 exit 1 則是查詢故障，不能混用。
if kind == 'argv':
    time.sleep(s.get('argv_sleep', 0))
    print(json.dumps({'executable': s['argv'][0], 'argv': s['argv']})); sys.exit(0)
sent = s.get('signalled', {}).get(pid)
if pid in s.get('gone', []) or (sent and time.time()-sent >= s.get('delay', 0)):
    sys.exit(1)
s['snapshots'] = s.get('snapshots', 0) + 1
path.write_text(json.dumps(s))
birth = 'Thu Oct 15 09:00:00 2026'
if s.get('identity_change') and s['snapshots'] >= 2:
    birth = 'Thu Oct 15 09:00:01 2026'
print(birth + ' ' + ' '.join(s['argv']))
''')
        for name in ('pgrep', 'ps', 'argv', 'kill', 'open', 'pkill'):
            (self.root / 'bin' / name).symlink_to(mock)
        # 正向切換矩陣用輕量的 shell pgrep，避免 Python fixture 啟動與 JSON I/O
        # 偶發吃掉產品固定的 2 秒外部命令期限；逾時失敗另由負向案例驗證。
        executable(self.root / 'bin/pgrep-fast', '''#!/bin/bash
printf 'pgrep %s\\n' "$*" >> "$MOCK_CALLS"
while IFS= read -r call; do
    [[ "$call" == 'kill -TERM 4242' ]] && exit 1
done < "$MOCK_CALLS"
printf '4242\\n'
''')
        self.env = dict(os.environ, HOME=str(self.root / 'home'), MOCK_ROOT=str(self.root),
                        MOCK_CALLS=str(self.root / 'calls'), TODAY='2026-10-15', WEEKDAY='4',
                        CURRENT_MINUTES='572', PATH=str(self.root / 'bin') + ':' + os.environ['PATH'],
                        CAPACITY_GUARD_SCRIPT=str(self.root / 'scripts/cleanup_logs.sh'))
        for key, name in (('PGREP', 'pgrep'), ('PS', 'ps'), ('ARGV', 'argv'), ('KILL', 'kill'), ('PKILL', 'pkill')):
            self.env['PRESENCE_' + key + '_BIN'] = str(self.root / 'bin' / name)

    def run_mock(self, argv, expected='arrive', entry='stop_mismatched_presence_monitor', **config):
        state = dict(pids=['4242'], argv=argv)
        state.update(config)
        (self.root / 'mock.json').write_text(json.dumps(state))
        (self.root / 'calls').write_text('')
        (self.root / 'logs/presence_state.json').write_text('{"date":"2026-10-15","didArrive":false,"didLeave":false}')
        self.env['CURRENT_MINUTES'] = '1080' if expected == 'leave' else '572'
        start = time.monotonic()
        result = subprocess.run(['bash', str(self.root / 'scripts' / (entry + '.sh')), expected],
                                env=self.env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=12)
        return result, (self.root / 'calls').read_text(), time.monotonic()-start

    def test_mode_and_argv_matrix(self):
        for expected, opposite in (('arrive', 'leave'), ('leave', 'arrive')):
            cases = [([str(self.native), '--monitor', '--stop-after-' + opposite], True),
                     ([str(self.native), '--monitor', '--stop-after-' + expected], False),
                     (['/foreign/presence-native', '--monitor', '--stop-after-' + opposite], False),
                     ([str(self.native), '--stop-after-' + opposite], False),
                     ([str(self.native), '--monitor'], False),
                     ([str(self.native), '--monitor', '--stop-after-arrive', '--stop-after-leave'], False),
                     ([str(self.native), '--monitor', '--target', '--stop-after-' + opposite], False),
                     ([str(self.native), '--monitor', '--target', 'x --stop-after-' + opposite], False),
                     ([str(self.native), '--monitor', '--target', 'x --stop-after-' + expected,
                       '--stop-after-' + opposite], False),
                     ([str(self.native), '--monitor', '--stop-after-' + opposite, '--stop-after-' + opposite], False),
                     ([str(self.native), '--monitor', '--stop-after-' + opposite + '-extra'], False)]
            for argv, should_stop in cases:
                with self.subTest(expected=expected, argv=argv):
                    result, calls, _ = self.run_mock(argv, expected)
                    self.assertEqual(result.returncode, 0, result.stdout)
                    self.assertEqual('kill -TERM 4242' in calls, should_stop, calls)
                    self.assertEqual(b'stopped_mismatched_monitor' in result.stdout, should_stop)

    def test_identity_change(self):
        result, calls, _ = self.run_mock([str(self.native), '--monitor', '--stop-after-leave'], identity_change=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertNotIn('kill ', calls)

    def test_delayed_exit(self):
        result, calls, elapsed = self.run_mock([str(self.native), '--monitor', '--stop-after-leave'], delay=.35)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertGreaterEqual(elapsed, .35)
        self.assertIn(b'stopped_mismatched_monitor', result.stdout)

    def test_delayed_exit_between_snapshot_and_argv(self):
        result, calls, elapsed = self.run_mock(
            [str(self.native), '--monitor', '--stop-after-leave'], delay=.35, argv_sleep=.4)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertGreaterEqual(elapsed, .35)
        self.assertIn(b'stopped_mismatched_monitor', result.stdout)
        self.assertEqual(calls.count('kill -TERM 4242'), 1)

    def test_signal_failure_and_vanish_continue(self):
        for vanish in (False, True):
            result, calls, _ = self.run_mock([str(self.native), '--monitor', '--stop-after-leave'],
                                            pids=['4242', '4243'], signal_failure=True, vanish_first=vanish)
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertIn('kill -TERM 4243', calls)
            self.assertNotIn(b'stopped_mismatched_monitor', result.stdout)
            self.assertIn(b'signal_failed', result.stdout)
            if vanish:
                self.assertIn(b'vanished', result.stdout)

    def test_vanish_is_benign(self):
        result, _, _ = self.run_mock([str(self.native), '--monitor', '--stop-after-leave'],
                                     signal_failure=True, vanish_first=True)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(b'vanished', result.stdout)

    def test_exit_deadline_blocks_start(self):
        result, calls, elapsed = self.run_mock([str(self.native), '--monitor', '--stop-after-leave'],
                                             entry='start_arrive_monitor', delay=30)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertLess(elapsed, 8)
        self.assertNotIn('open ', calls)
        self.assertNotIn(b'stopped_mismatched_monitor', result.stdout)

    def test_entry_pgrep_statuses(self):
        for expected in ('arrive', 'leave'):
            for entry in ('stop_mismatched_presence_monitor', 'start_' + expected + '_monitor',
                          'run_' + expected + '_monitor_once', 'ensure_workday_monitor'):
                for error_at in (1, 2):
                    if entry == 'stop_mismatched_presence_monitor' and error_at == 2:
                        continue
                    with self.subTest(entry=entry, error_at=error_at):
                        result, calls, _ = self.run_mock([], expected, entry, pids=[], pgrep_error=2, error_at=error_at)
                        self.assertNotEqual(result.returncode, 0, result.stdout)
                        self.assertNotIn('open ', calls)
                        self.assertNotIn('guard', calls)
                        logs = b''.join(p.read_bytes() for p in (self.root / 'logs').glob('*.log'))
                        self.assertIn(b'pgrep_failed', result.stdout + logs)

        # 可控超時只驗證 fail closed，不讓正向矩陣依賴重型 Python mock 的排程耗時。
        result, calls, _ = self.run_mock([], entry='start_arrive_monitor', pgrep_sleep=3)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(b'pgrep_failed', result.stdout)
        self.assertNotIn('open ', calls)
        self.assertNotIn('guard', calls)

    def test_entry_opposite_success_and_signal_rejection(self):
        # 此矩陣只量測切換語意；產品的 pgrep timeout 交由負向案例單獨驗證。
        with mock.patch.dict(self.env, PRESENCE_PGREP_BIN=str(self.root / 'bin/pgrep-fast')):
            for expected, opposite in (('arrive', 'leave'), ('leave', 'arrive')):
                argv = [str(self.native), '--monitor', '--stop-after-' + opposite]
                for entry in ('start_' + expected + '_monitor', 'run_' + expected + '_monitor_once', 'ensure_workday_monitor'):
                    for denied in (False, True):
                        with self.subTest(entry=entry, denied=denied):
                            result, calls, _ = self.run_mock(argv, expected, entry, signal_failure=denied)
                            self.assertEqual(result.returncode == 0, not denied, result.stdout)
                            self.assertEqual('open ' in calls, not denied, calls)
                            self.assertIn('kill -TERM 4242', calls)

    def test_existing_same_and_unknown_block_replacement(self):
        for flags in (['--stop-after-arrive'], []):
            result, calls, _ = self.run_mock([str(self.native), '--monitor'] + flags,
                                           entry='start_arrive_monitor')
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertNotIn('kill ', calls)
            self.assertNotIn('open ', calls)


if __name__ == '__main__':
    unittest.main()
