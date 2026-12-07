#!/usr/bin/env python3
"""Collect machine-readable parity evidence for issue #102.

Writes one JSON file with the exact toolchain, simulator runtimes and
devices installed on the CI runner, plus the test/production denominator.
Honesty rules (from the issue): declaring iOS 15 as a minimum does not
prove an iOS 15 device test ran, so physical-device and iOS-15-runtime
claims are explicit booleans, never implied.

Standard library only. Usage:
    python3 scripts/collect_parity_evidence.py OUTPUT_JSON
"""

from __future__ import annotations

import datetime
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def sh(cmd: list[str]) -> str:
    """Run a fact-collecting command. Fail closed: a nonzero exit raises,
    so a broken toolchain never becomes silently empty evidence."""
    result = subprocess.run(cmd, capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit(
            f"evidence command failed ({result.returncode}): {' '.join(cmd)}"
        )
    return result.stdout.strip()


def sh_json(cmd: list[str], required: list[str]) -> dict:
    """Fail closed on empty or malformed JSON: a successful artifact must
    never claim empty inventories it never actually measured."""
    out = sh(cmd)
    try:
        parsed = json.loads(out) if out else None
    except json.JSONDecodeError:
        parsed = None
    if not isinstance(parsed, dict) or not parsed:
        raise SystemExit(f"evidence command returned empty or invalid JSON: {' '.join(cmd)}")
    missing = [key for key in required if key not in parsed]
    if missing:
        raise SystemExit(
            f"evidence JSON missing expected fields {missing}: {' '.join(cmd)}")
    return parsed


FULL_SHA = re.compile(r"[0-9a-f]{40}([0-9a-f]{24})?")


def valid_sha(value: object) -> bool:
    """A full lowercase hex commit id (40 chars, or 64 for SHA-256 repos); abbreviated,
    mixed-case or padded strings do not count as provenance."""
    return isinstance(value, str) and FULL_SHA.fullmatch(value) is not None


def ci_refs() -> dict:
    """Git provenance, labelled: a pull_request run checks out the synthetic
    merge commit by default, so the workspace SHA can differ from the PR
    head under review. Record head/base from the event payload alongside
    the workspace SHA; never let one masquerade as the other.

    Fail closed: on a pull_request run, a missing or malformed event payload
    or missing or non-SHA head/base values aborts instead of writing workspace-only
    provenance that looks like PR evidence (issue #124). Other events
    (workflow_dispatch, push) have no PR and record the workspace SHA only."""
    refs: dict[str, str] = {"workspace_sha": sh(["git", "rev-parse", "HEAD"])}
    is_pr = os.environ.get("GITHUB_EVENT_NAME") == "pull_request"
    event_path = os.environ.get("GITHUB_EVENT_PATH")
    event = None
    if event_path:
        try:
            event = json.loads(Path(event_path).read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            event = None
    pr = event.get("pull_request") if isinstance(event, dict) else None
    if isinstance(pr, dict):
        head = (pr.get("head") or {}).get("sha") if isinstance(pr.get("head"), dict) else None
        base = (pr.get("base") or {}).get("sha") if isinstance(pr.get("base"), dict) else None
        if valid_sha(head):
            refs["pull_request_head_sha"] = head
        if valid_sha(base):
            refs["pull_request_base_sha"] = base
    if is_pr:
        missing = [k for k in ("pull_request_head_sha", "pull_request_base_sha") if k not in refs]
        if missing:
            raise SystemExit(
                f"pull_request run without usable event provenance (missing {missing}); "
                "refusing to write workspace-only evidence")
    return refs


def count_test_functions() -> int:
    total = 0
    for path in (ROOT / "Tests").rglob("*.swift"):
        total += len(re.findall(r"func test\w+\(", path.read_text(encoding="utf-8")))
    return total


def count_production_types() -> int:
    total = 0
    for path in (ROOT / "Sources").rglob("*.swift"):
        total += len(re.findall(
            r"\b(?:final class|class|struct|enum|protocol)\s+\w+",
            path.read_text(encoding="utf-8")))
    return total


def main() -> None:
    out_path = Path(sys.argv[1])
    runtimes = sh_json(["xcrun", "simctl", "list", "runtimes", "-j"], ["runtimes"])["runtimes"]
    devices = sh_json(["xcrun", "simctl", "list", "devices", "available", "-j"], ["devices"])["devices"]
    ios_runtimes = [
        {
            "name": r.get("name"),
            "version": r.get("version"),
            "identifier": r.get("identifier"),
            "available": bool(r.get("isAvailable")),
        }
        for r in runtimes
        if "iOS" in (r.get("name") or "")
    ]
    iphone_devices = [
        {"runtime": runtime_key, "name": d.get("name"), "udid": d.get("udid")}
        for runtime_key, entries in devices.items()
        for d in entries
        if (d.get("name") or "").startswith("iPhone")
    ]
    has_ios15_runtime = any(
        (r["version"] or "").startswith("15.") for r in ios_runtimes if r["available"]
    )
    evidence = {
        "issue": 102,
        "collected_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "git": ci_refs(),
        "xcodebuild_version": sh(["xcodebuild", "-version"]),
        "available_ios_runtimes": ios_runtimes,
        "available_iphone_simulators": iphone_devices,
        "denominator": {
            "production_swift_files": len(list((ROOT / "Sources").rglob("*.swift"))),
            "production_type_declarations": count_production_types(),
            "test_swift_files": len(list((ROOT / "Tests").rglob("*.swift"))),
            "test_functions": count_test_functions(),
        },
        "claims": {
            "ios15_runtime_available_on_runner": has_ios15_runtime,
            "ios15_device_test_ran": False,
            "physical_device_test_ran": False,
            "live_municipal_dispatch": False,
            "note": (
                "Simulator-only evidence on the free public macOS runner. "
                "Declaring iOS 15 as the minimum does not prove an iOS 15 "
                "device test ran; none did. No paid CI, enrollment, release "
                "or live dispatch is authorized or performed."
            ),
        },
    }
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(evidence, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"wrote {out_path}: "
          f"{len(ios_runtimes)} runtimes, {len(iphone_devices)} simulators, "
          f"{evidence['denominator']['test_functions']} test functions over "
          f"{evidence['denominator']['production_swift_files']} production files")


if __name__ == "__main__":
    main()
