#!/usr/bin/env python3
"""偵測附近 Apple 裝置的實驗探針。

這個版本只收證據，不會打卡、不會登入 104。
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import subprocess
import sys
import time
from pathlib import Path
from typing import Any


CONFIG_DIR = Path(__file__).resolve().parents[1] / "config"
LOCAL_CONFIG = CONFIG_DIR / "devices.local.json"
DEFAULT_CONFIG = LOCAL_CONFIG if LOCAL_CONFIG.is_file() else CONFIG_DIR / "devices.example.json"
SERVICE_TYPES = [
    "_airdrop._tcp",
    "_companion-link._tcp",
    "_apple-mobdev2._tcp",
    "_device-info._tcp",
    "_airplay._tcp",
]


def run_command(command: list[str], timeout: float = 3.0) -> tuple[int | None, str]:
    try:
        result = subprocess.run(
            command,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return result.returncode, (result.stdout or "") + (result.stderr or "")
    except subprocess.TimeoutExpired as exc:
        output = (exc.stdout or "") + (exc.stderr or "")
        if isinstance(output, bytes):
            output = output.decode(errors="replace")
        return None, output
    except FileNotFoundError:
        return 127, ""


def load_config(path: Path) -> dict[str, Any]:
    with path.open("r", encoding="utf-8") as file:
        return json.load(file)


def normalize(value: str) -> str:
    return value.casefold().replace("’", "'").strip()


def contains_any(output: str, names: list[str]) -> list[str]:
    haystack = normalize(output)
    return [name for name in names if normalize(name).removesuffix(".local") in haystack]


def probe_dns_name(name: str) -> dict[str, Any]:
    base_name = name.removesuffix(".local")
    checks = [
        ["dscacheutil", "-q", "host", "-a", "name", f"{base_name}.local"],
        ["ping", "-c", "1", "-W", "1000", f"{base_name}.local"],
        ["dns-sd", "-G", "v4v6", f"{base_name}.local"],
    ]
    hits: list[dict[str, Any]] = []
    for command in checks:
        code, output = run_command(command, timeout=3)
        if code == 0 and output.strip():
            hits.append({"command": command[0], "output": output.strip()[:500]})
    return {"name": name, "hits": hits}


def probe_services(names: list[str]) -> list[dict[str, Any]]:
    hits: list[dict[str, Any]] = []
    for service_type in SERVICE_TYPES:
        code, output = run_command(["dns-sd", "-B", service_type, "local"], timeout=4)
        matched = contains_any(output, names)
        if matched:
            hits.append(
                {
                    "service": service_type,
                    "matched_names": matched,
                    "returncode": code,
                    "output": output.strip()[:1000],
                }
            )
    return hits


def probe_arp(names: list[str]) -> list[dict[str, Any]]:
    code, output = run_command(["arp", "-a"], timeout=3)
    matched = contains_any(output, names)
    if matched:
        return [{"matched_names": matched, "returncode": code, "output": output.strip()[:1000]}]
    return []


def probe_bluetooth(names: list[str]) -> list[dict[str, Any]]:
    code, output = run_command(["system_profiler", "SPBluetoothDataType"], timeout=8)
    matched = contains_any(output, names)
    if matched:
        return [{"matched_names": matched, "returncode": code, "output": output.strip()[:1000]}]
    return []


def probe_target(target: dict[str, Any]) -> dict[str, Any]:
    names = target["names"]
    dns_results = [probe_dns_name(name) for name in names]
    service_hits = probe_services(names)
    arp_hits = probe_arp(names)
    bluetooth_hits = probe_bluetooth(names)

    positive = bool(
        service_hits
        or arp_hits
        or bluetooth_hits
        or any(result["hits"] for result in dns_results)
    )

    return {
        "id": target["id"],
        "role": target.get("role", "primary"),
        "names": names,
        "present": positive,
        "evidence": {
            "dns": dns_results,
            "bonjour_services": service_hits,
            "arp": arp_hits,
            "bluetooth": bluetooth_hits,
        },
    }


def run_once(config: dict[str, Any]) -> dict[str, Any]:
    return {
        "timestamp": dt.datetime.now().astimezone().isoformat(timespec="seconds"),
        "targets": [probe_target(target) for target in config["targets"]],
    }


def append_jsonl(path: Path, record: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a", encoding="utf-8") as file:
        file.write(json.dumps(record, ensure_ascii=False) + "\n")


def main() -> int:
    parser = argparse.ArgumentParser(description="附近裝置偵測探針")
    parser.add_argument("--config", type=Path, default=DEFAULT_CONFIG)
    parser.add_argument("--log", type=Path, default=Path("logs/presence.jsonl"))
    parser.add_argument("--watch", type=int, default=0, help="每 N 秒重跑一次；0 表示只跑一次")
    args = parser.parse_args()

    config = load_config(args.config)
    while True:
        record = run_once(config)
        append_jsonl(args.log, record)
        print(json.dumps(record, ensure_ascii=False, indent=2))
        sys.stdout.flush()
        if args.watch <= 0:
            return 0
        time.sleep(args.watch)


if __name__ == "__main__":
    raise SystemExit(main())
