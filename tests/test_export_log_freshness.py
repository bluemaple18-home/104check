#!/usr/bin/env python3

from __future__ import annotations

import datetime as dt
import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
MODULE_PATH = ROOT / "scripts" / "export_log_freshness.py"
SPEC = importlib.util.spec_from_file_location("export_log_freshness", MODULE_PATH)
assert SPEC is not None and SPEC.loader is not None
exporter = importlib.util.module_from_spec(SPEC)
sys.modules["export_log_freshness"] = exporter
SPEC.loader.exec_module(exporter)


class LogFreshnessExporterTest(unittest.TestCase):
    def test_current_logs_are_ok(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            log_dir = Path(tmpdir)
            self._write_all_logs(log_dir, "2026-07-01T10:00:00Z")

            summary = exporter.build_summary(log_dir, self._utc("2026-07-01T10:20:00Z"))

            self.assertEqual(summary["status"], "ok")
            self.assertEqual(summary["blockers"], [])
            self.assertEqual(summary["monitors"]["workday_guard"]["latest_at"], "2026-07-01T10:00:00Z")

    def test_stale_and_missing_logs_block_summary(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            log_dir = Path(tmpdir)
            self._write_all_logs(log_dir, "2026-07-01T08:00:00Z")
            (log_dir / "native_ble.jsonl").unlink()

            summary = exporter.build_summary(log_dir, self._utc("2026-07-01T10:00:00Z"))

            blockers = {item["monitor"]: item["status"] for item in summary["blockers"]}
            self.assertEqual(summary["status"], "blocked")
            self.assertEqual(blockers["workday_guard"], "stale")
            self.assertEqual(blockers["presence_native"], "missing")

    def _write_all_logs(self, log_dir: Path, timestamp: str) -> None:
        jsonl_payload = json.dumps({"timestamp": timestamp, "status": "success"}, ensure_ascii=False)
        for name in (
            "104_session_check.jsonl",
            "104_punch.jsonl",
            "timecard_notify.jsonl",
            "native_ble.jsonl",
        ):
            (log_dir / name).write_text(jsonl_payload + "\n", encoding="utf-8")

        text_line = f"{timestamp.replace('Z', '+0000')} skip already_completed\n"
        for name in ("arrive_monitor_launchd.log", "leave_monitor_launchd.log", "workday_guard.log"):
            (log_dir / name).write_text(text_line, encoding="utf-8")

        state = {"date": "2026-07-01", "didArrive": True, "didLeave": True, "lastSeenAt": timestamp}
        (log_dir / "presence_state.json").write_text(json.dumps(state), encoding="utf-8")

    def _utc(self, timestamp: str) -> dt.datetime:
        parsed = exporter.parse_timestamp(timestamp)
        assert parsed is not None
        return parsed


if __name__ == "__main__":
    unittest.main()
