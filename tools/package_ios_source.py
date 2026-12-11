#!/usr/bin/env python3
"""Package the iOS source project (0.2.0 build 2) without caches or signing material."""
from __future__ import annotations
import hashlib
import json
from pathlib import Path
import zipfile

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "ios"
WORKFLOWS = ROOT / ".github"
DIST = ROOT / "dist"
VERSION = "0.2.0"
BUILD = "2"
EXCLUDE_PARTS = {"build", ".gradle", ".git", "dist", "__pycache__", "xcuserdata", ".idea", "node_modules", ".swiftpm"}
EXCLUDE_NAMES = {".DS_Store"}
# One-shot integration generators are not build inputs.
SKIP_UNDERSCORE_TOOLS = True


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main() -> None:
    if not (IOS / "VehicleBridge.xcodeproj" / "project.pbxproj").is_file():
        raise FileNotFoundError("Missing iOS project")
    DIST.mkdir(exist_ok=True)
    archive = DIST / f"VehicleBridge-ios-{VERSION}-build{BUILD}.zip"
    included: list[tuple[Path, str]] = []
    for path in sorted(IOS.rglob("*")):
        if not path.is_file():
            continue
        rel = path.relative_to(IOS)
        parts = rel.parts
        if EXCLUDE_PARTS.intersection(parts) or path.name in EXCLUDE_NAMES:
            continue
        if SKIP_UNDERSCORE_TOOLS and len(parts) >= 2 and parts[0] == "tools" and parts[1].startswith("_"):
            continue
        included.append((path, rel.as_posix()))
    # Include CI workflows so the cloud build is reproducible from the zip alone.
    for wf in sorted(WORKFLOWS.rglob("*")):
        if not wf.is_file():
            continue
        included.append((wf, ".github/" + wf.relative_to(WORKFLOWS).as_posix()))
    with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as out:
        for source, rel in included:
            info = zipfile.ZipInfo("VehicleBridge-ios-" + VERSION + "/" + rel, date_time=(2026, 1, 1, 0, 0, 0))
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            out.writestr(info, source.read_bytes())
    with zipfile.ZipFile(archive) as check:
        assert check.testzip() is None, "archive CRC failed"
    manifest = {
        "file": archive.name,
        "bytes": archive.stat().st_size,
        "sha256": sha(archive),
        "files": len(included),
    }
    (DIST / "VehicleBridge-ios-0.2.0-build2-manifest.json").write_text(
        json.dumps({"version": VERSION, "build": BUILD, "artifact": manifest}, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    print(json.dumps(manifest, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
