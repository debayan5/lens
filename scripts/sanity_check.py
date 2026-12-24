#!/usr/bin/env python3
"""Fast checks that run before the slow iOS build (and before every zip is made).

It fails in seconds with a plain message instead of failing after minutes on a Mac runner.
Run it yourself any time:  python3 scripts/sanity_check.py
"""
import json
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
errors = []


def err(msg):
    errors.append(msg)


swift_files = sorted(root.glob("*.swift"))
if not swift_files:
    err("no .swift files found in the repo root")

for p in swift_files:
    text = p.read_text(encoding="utf-8")
    if text.count("{") != text.count("}"):
        err(f"{p.name}: unbalanced braces ({text.count('{')} open, {text.count('}')} close)")
    for n, line in enumerate(text.splitlines(), 1):
        # a failed find-and-replace can leave "\1" or "\g<1>" behind (this once deleted the shutter button)
        if re.match(r"^\s*\\[0-9]", line) or "\\g<" in line:
            err(f"{p.name}:{n}: leftover text-replacement marker: {line.strip()[:70]}")
        if re.match(r"^(<<<<<<<|>>>>>>>|=======)", line):
            err(f"{p.name}:{n}: merge conflict marker")

# things the app can not work without
required = {
    "ContentView.swift": ["m.capture()", "bottomBar", "modeSelector", "topBar"],
    "CameraModel.swift": ["func capture()", "func select(", "func setMode("],
}
for name, needles in required.items():
    f = root / name
    if not f.exists():
        err(f"{name} is missing")
        continue
    t = f.read_text(encoding="utf-8")
    for needle in needles:
        if needle not in t:
            err(f"{name}: expected to find '{needle}' (something important was deleted)")

# every Swift file must be listed in project.yml, or the build leaves it out
proj = root / "project.yml"
if proj.exists():
    ptxt = proj.read_text(encoding="utf-8")
    for p in swift_files:
        if p.name != "make_icon.swift" and f"- {p.name}" not in ptxt:
            err(f"{p.name} is not listed under sources in project.yml")
    m = re.search(r'MARKETING_VERSION:\s*"([^"]+)"', ptxt)
    version = m.group(1) if m else None
else:
    err("project.yml is missing")
    version = None

# the changelog must parse and describe the version being built
cl = root / "changelog.json"
if cl.exists():
    try:
        data = json.loads(cl.read_text(encoding="utf-8"))
        top = data["versions"][0]["version"]
        if version and top != version:
            err(f"changelog.json top version {top} does not match project.yml version {version}")
    except Exception as e:  # noqa: BLE001
        err(f"changelog.json is not valid: {e}")
else:
    err("changelog.json is missing")

if errors:
    for e in errors:
        print(f"::error::{e}")
    print(f"\nSanity check FAILED with {len(errors)} problem(s). Fix them before building.")
    sys.exit(1)

print(f"Sanity check passed: {len(swift_files)} Swift files, version {version}.")
