#!/usr/bin/env python3
"""Verify vendored files against the pinned official-source hashes; no network."""
import hashlib
import json
from pathlib import Path

root = Path(__file__).resolve().parents[1]
total = 0
lock = json.loads((root / "vendor-lock.json").read_text())
for component in lock["components"]:
    if "licenseResource" in component:
        directory = root / "Vendor" / component["name"]
        actual = {str(p.relative_to(root)) for p in directory.rglob("*") if p.is_file() and p.name != ".DS_Store"}
        if actual != set(component["files"]):
            raise SystemExit(f"Unpinned or missing upstream file in {directory}")
        notice = root / component["licenseResource"]
        if hashlib.sha256(notice.read_bytes()).hexdigest() != component["licenseResourceSHA256"]:
            raise SystemExit(f"Offline license differs: {notice}")
    for name, expected in component["files"].items():
        target = root / name
        if not target.is_file() or hashlib.sha256(target.read_bytes()).hexdigest() != expected:
            raise SystemExit(f"Upstream file differs: {target}")
        total += 1
print(f"Verified {total} upstream files; no modifications.")
