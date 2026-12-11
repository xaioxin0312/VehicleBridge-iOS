#!/usr/bin/env python3
"""Check portable phone release inputs and, optionally, the published snapshot."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import zipfile

import package_phone_diagnostics as release

FROZEN_IOS = {
    "ios/VehicleBridge/BLEDiagnosticsManager.swift": "71edf9a056d644a3ac6be442081d5464e3c9767685f0ce513cbf7f9f9f69ac95",
    "ios/VehicleBridge/BLEDiagnosticsView.swift": "c25750a04a32021de79b36122eac39bf42b0dc9b3e48cac8d260226ccdbc5008",
    "ios/VehicleBridge/ContentView.swift": "b44963c76c6f146721caa7adc3b23897305080c4f8f9345bd0af1e29e3b2b8e6",
    "ios/VehicleBridge/Info.plist": "52cce8e723e43ecf2d8a630e5305806c9322a415cf7f72e8b79acd4d358b4420",
    "ios/VehicleBridge.xcodeproj/project.pbxproj": "82d834de1d0154b3642fae51c842fa79bbb78e2e177a92913ad0fe842b91f35f",
}
LINK = re.compile(r"\]\(<([^>]+)>\)")


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def resolve_link(source: str, target: str) -> str:
    require(not PurePosixPath(target).is_absolute(), f"Absolute local link: {target}")
    parts = list(PurePosixPath(source).parent.parts)
    for part in PurePosixPath(target).parts:
        if part == "..":
            require(bool(parts), f"Link escapes package: {source}: {target}")
            parts.pop()
        elif part != ".":
            parts.append(part)
    return "/".join(parts)


def check_links(files: list[tuple[Path, str]], kind: str) -> int:
    available = {"VehicleBridge/" + relative for _, relative in files}
    count = 0
    for path, relative in files:
        if path.suffix.lower() != ".md":
            continue
        for target in LINK.findall(path.read_text(encoding="utf-8")):
            if "://" in target or target.startswith("#"):
                continue
            resolved = resolve_link("VehicleBridge/" + relative, target.split("#", 1)[0])
            require(resolved in available, f"Broken {kind} link: {relative}: {target}")
            count += 1
    return count


def check_zip(path: Path, files: list[tuple[Path, str]]) -> int:
    expected = {"VehicleBridge/" + relative: source for source, relative in files}
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        require(len(names) == len(set(names)), f"Duplicate ZIP entry: {path.name}")
        require(set(names) == set(expected), f"ZIP input set changed: {path.name}")
        require(archive.testzip() is None, f"ZIP CRC error: {path.name}")
        for name in names:
            relative = PurePosixPath(name)
            require(not relative.is_absolute() and ".." not in relative.parts, f"Invalid ZIP path: {name}")
            require(not release.BLOCKED_PARTS.intersection(relative.parts), f"Excluded ZIP directory: {name}")
            require(relative.suffix.lower() not in release.BLOCKED_EXT, f"Excluded ZIP extension: {name}")
            require(relative.name not in release.BLOCKED_NAMES, f"Excluded ZIP file: {name}")
            digest = hashlib.sha256(archive.read(name)).hexdigest()
            require(digest == release.sha256(expected[name]), f"ZIP content changed: {name}")
    return len(expected)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--published", action="store_true", help="also verify the independent release directory")
    options = parser.parse_args()
    require(release.sha256(release.APK) == release.EXPECTED_APK_SHA256, "Diagnostic APK differs from frozen build")
    for relative, expected in FROZEN_IOS.items():
        require(release.sha256(release.ROOT / relative) == expected, f"Frozen iOS input changed: {relative}")
    preserved = release.old_artifacts()
    sources = release.inputs(release.SOURCE_ITEMS)
    clients = release.inputs(release.CLIENT_ITEMS)
    source_links = check_links(sources, "source")
    client_links = check_links(clients, "client")
    standalone = [(release.ROOT / name, name) for name in ("PHONE-CONNECTION.md", "VALIDATION-PHONE-0.1.0.md")]
    standalone_links = check_links(standalone, "standalone")
    result = {
        "status": "PASS",
        "sourceFiles": len(sources),
        "clientFiles": len(clients),
        "markdownLinks": source_links + client_links + standalone_links,
        "frozenIosFiles": len(FROZEN_IOS),
        "historicalArtifactsAndLedgers": len(preserved),
        "published": options.published,
    }
    if options.published:
        manifest = json.loads((release.OUT / "release-manifest.json").read_text(encoding="utf-8"))
        require(manifest["sourceFiles"] == len(sources) and manifest["clientFiles"] == len(clients), "Manifest input counts differ")
        require(manifest["vehicleControlImplemented"] is False, "Manifest vehicle-control scope differs")
        require(manifest["ios"]["compiled"] is False, "Manifest iOS compilation scope differs")
        rows = manifest["artifacts"]
        require(len(rows) == 5 and len({row["file"] for row in rows}) == 5, "Unexpected artifact manifest")
        sums = []
        for row in rows:
            name = row["file"]
            require(PurePosixPath(name).name == name and "\\" not in name, f"Invalid artifact filename: {name}")
            artifact = release.OUT / name
            require(artifact.stat().st_size == row["bytes"], f"Artifact size mismatch: {name}")
            require(release.sha256(artifact) == row["sha256"], f"Artifact hash mismatch: {name}")
            sums.append(f"{row['sha256']}  {name}\n")
        require((release.OUT / "SHA256SUMS.txt").read_text(encoding="utf-8") == "".join(sums), "Checksum ledger mismatch")
        result["sourceZipEntries"] = check_zip(release.OUT / f"VehicleBridge-source-phone-{release.VERSION}.zip", sources)
        result["clientZipEntries"] = check_zip(release.OUT / f"VehicleBridge-phone-clients-{release.VERSION}.zip", clients)
        for name in ("PHONE-CONNECTION.md", "VALIDATION-PHONE-0.1.0.md"):
            require(release.sha256(release.OUT / name) == release.sha256(release.ROOT / name), f"Standalone document differs: {name}")
        result["artifacts"] = len(rows)
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
