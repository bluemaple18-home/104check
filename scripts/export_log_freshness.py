#!/usr/bin/env python3
"""匯出 104check 營運 log freshness 摘要。

這支腳本只讀既有 log，不會觸發打卡、通知或 launchd 變更。
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any


UTC = dt.timezone.utc
TEXT_TS_RE = re.compile(r"^(?P<timestamp>\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{4}|[+-]\d{2}:\d{2}))\b")


@dataclass(frozen=True)
class SourceSpec:
    monitor: str
    path: str
    parser: str
    stale_after_minutes: int


SOURCES = [
    SourceSpec("arrive_monitor", "arrive_monitor_launchd.log", "text", 36 * 60),
    SourceSpec("leave_monitor", "leave_monitor_launchd.log", "text", 36 * 60),
    SourceSpec("session_check", "104_session_check.jsonl", "jsonl", 24 * 60),
    SourceSpec("workday_guard", "workday_guard.log", "text", 30),
    SourceSpec("timecard_events", "104_punch.jsonl", "jsonl", 36 * 60),
    SourceSpec("notify", "timecard_notify.jsonl", "jsonl", 36 * 60),
    SourceSpec("presence_native", "native_ble.jsonl", "jsonl", 36 * 60),
    SourceSpec("presence_state", "presence_state.json", "json", 36 * 60),
]


def parse_timestamp(value: str) -> dt.datetime | None:
    value = value.strip()
    if not value:
        return None
    if value.endswith("Z"):
        value = f"{value[:-1]}+00:00"
    elif re.search(r"[+-]\d{4}$", value):
        value = f"{value[:-5]}{value[-5:-2]}:{value[-2:]}"
    try:
        parsed = dt.datetime.fromisoformat(value)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=UTC)
    return parsed.astimezone(UTC)


def timestamp_from_json_object(payload: dict[str, Any]) -> dt.datetime | None:
    for key in ("timestamp", "lastLeaveAttemptAt", "lastSeenAt", "generated_at"):
        value = payload.get(key)
        if isinstance(value, str):
            parsed = parse_timestamp(value)
            if parsed is not None:
                return parsed
    return None


def latest_jsonl_timestamp(path: Path) -> tuple[dt.datetime | None, int, int]:
    latest: dt.datetime | None = None
    records = 0
    parse_errors = 0
    with path.open("r", encoding="utf-8") as file:
        for line in file:
            if not line.strip():
                continue
            records += 1
            try:
                payload = json.loads(line)
            except json.JSONDecodeError:
                parse_errors += 1
                continue
            if not isinstance(payload, dict):
                parse_errors += 1
                continue
            parsed = timestamp_from_json_object(payload)
            if parsed is not None and (latest is None or parsed > latest):
                latest = parsed
    return latest, records, parse_errors


def latest_json_timestamp(path: Path) -> tuple[dt.datetime | None, int, int]:
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError:
        return None, 0, 1
    if not isinstance(payload, dict):
        return None, 0, 1
    return timestamp_from_json_object(payload), 1, 0


def latest_text_timestamp(path: Path) -> tuple[dt.datetime | None, int, int]:
    latest: dt.datetime | None = None
    records = 0
    with path.open("r", encoding="utf-8", errors="replace") as file:
        for line in file:
            match = TEXT_TS_RE.match(line)
            if match is None:
                continue
            parsed = parse_timestamp(match.group("timestamp"))
            if parsed is None:
                continue
            records += 1
            if latest is None or parsed > latest:
                latest = parsed
    return latest, records, 0


def latest_file_mtime(path: Path) -> dt.datetime:
    return dt.datetime.fromtimestamp(path.stat().st_mtime, tz=UTC)


def inspect_source(log_dir: Path, spec: SourceSpec, now: dt.datetime) -> dict[str, Any]:
    path = log_dir / spec.path
    result: dict[str, Any] = {
        "path": f"logs/{spec.path}",
        "status": "missing",
        "latest_at": None,
        "age_minutes": None,
        "stale_after_minutes": spec.stale_after_minutes,
        "records_seen": 0,
        "parse_errors": 0,
    }

    if not path.exists():
        return result

    if spec.parser == "jsonl":
        latest, records, parse_errors = latest_jsonl_timestamp(path)
    elif spec.parser == "json":
        latest, records, parse_errors = latest_json_timestamp(path)
    else:
        latest, records, parse_errors = latest_text_timestamp(path)

    if latest is None:
        latest = latest_file_mtime(path)

    age_minutes = max(0, int((now - latest).total_seconds() // 60))
    status = "ok" if age_minutes <= spec.stale_after_minutes else "stale"
    result.update(
        {
            "status": status,
            "latest_at": latest.isoformat().replace("+00:00", "Z"),
            "age_minutes": age_minutes,
            "records_seen": records,
            "parse_errors": parse_errors,
        }
    )
    return result


def build_summary(log_dir: Path, now: dt.datetime) -> dict[str, Any]:
    monitors = {spec.monitor: inspect_source(log_dir, spec, now) for spec in SOURCES}
    blockers = [
        {
            "monitor": monitor,
            "status": detail["status"],
            "path": detail["path"],
            "latest_at": detail["latest_at"],
        }
        for monitor, detail in monitors.items()
        if detail["status"] in {"missing", "stale"}
    ]
    status = "ok" if not blockers else "blocked"
    return {
        "schema_version": 1,
        "team_id": "job104",
        "generated_at": now.isoformat().replace("+00:00", "Z"),
        "status": status,
        "monitors": monitors,
        "blockers": blockers,
        "mutation_boundary": "read_only_no_punch_no_notify_no_launchd_change",
        "source_paths": [f"logs/{spec.path}" for spec in SOURCES],
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="匯出 104check log freshness 摘要")
    parser.add_argument("--log-dir", type=Path, default=Path("logs"))
    parser.add_argument("--output", type=Path, default=Path(".work/log-freshness-exporter/summary.json"))
    parser.add_argument("--now", help="測試用 ISO timestamp；預設使用目前 UTC 時間")
    args = parser.parse_args()

    now = parse_timestamp(args.now) if args.now else dt.datetime.now(tz=UTC)
    if now is None:
        parser.error("--now must be an ISO timestamp")

    summary = build_summary(args.log_dir, now)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(summary, ensure_ascii=False))
    return 0 if summary["status"] == "ok" else 1


if __name__ == "__main__":
    raise SystemExit(main())
