#!/usr/bin/env python3
"""Publish the phone diagnostic snapshot separately from the historical 1.0.0 release.

No build, signing, cloud access, or key backup happens here. Existing output files
are rejected instead of overwritten. Run from any directory with Python 3.10+.
"""
from __future__ import annotations

import hashlib
import json
from pathlib import Path, PurePosixPath
import shutil
import zipfile

ROOT = Path(__file__).resolve().parents[1]
VERSION = "0.1.0"
OUT = ROOT / "dist" / f"phone-diagnostics-{VERSION}"
APK = ROOT / "phone-diagnostics/build/outputs/apk/release/phone-diagnostics-release.apk"
EXPECTED_APK_SHA256 = "cf4df3cf43ce50ce52c04139a2194cc623d93aaaaf9813d570c3486ebe1046a2"
SOURCE_ITEMS = [
    "README.md", "PHONE-CONNECTION.md", "VALIDATION.md", "VALIDATION-PHONE-0.1.0.md",
    "protocol.md", "build.gradle", "settings.gradle", "gradlew", "gradlew.bat",
    "gradle/wrapper/gradle-wrapper.jar", "gradle/wrapper/gradle-wrapper.properties",
    "app/build.gradle", "app/proguard-rules.pro", "app/src",
    "phone-diagnostics/build.gradle", "phone-diagnostics/README.md", "phone-diagnostics/src",
    "web-viewer", "ios", "broker", "protocol-lab",
    "tools/check_structure.py", "tools/package_phone_diagnostics.py", "tools/validate_phone_release.py",
]
CLIENT_ITEMS = [
    "PHONE-CONNECTION.md", "VALIDATION-PHONE-0.1.0.md", "protocol.md",
    "phone-diagnostics/README.md", "web-viewer", "ios", "broker", "protocol-lab",
]
BLOCKED_PARTS = {"build", ".gradle", ".git", "dist", "__pycache__", "xcuserdata", "node_modules", ".idea"}
BLOCKED_EXT = {".jks", ".keystore", ".p12", ".pfx", ".pem", ".key", ".mobileprovision", ".class", ".pyc"}
BLOCKED_NAMES = {"local.properties", ".DS_Store", ".env", "signing.properties"}


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def inputs(items: list[str]) -> list[tuple[Path, str]]:
    result: dict[str, Path] = {}
    for name in items:
        source = ROOT / name
        if not source.exists():
            raise FileNotFoundError(f"Missing input: {name}")
        candidates = [source] if source.is_file() else sorted(source.rglob("*"))
        for path in candidates:
            if not path.is_file():
                continue
            if path.is_symlink():
                raise ValueError(f"Symbolic link in release input: {path}")
            rel = path.relative_to(ROOT)
            if BLOCKED_PARTS.intersection(rel.parts) or path.name in BLOCKED_NAMES:
                continue
            if path.suffix.lower() in BLOCKED_EXT:
                raise ValueError(f"Private material or build output in source input: {rel}")
            path.resolve().relative_to(ROOT.resolve())
            result[rel.as_posix()] = path
    return [(path, rel) for rel, path in sorted(result.items())]


def zip_source(destination: Path, files: list[tuple[Path, str]]) -> None:
    with zipfile.ZipFile(destination, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as output:
        for path, rel in files:
            info = zipfile.ZipInfo("VehicleBridge/" + rel, date_time=(2026, 1, 1, 0, 0, 0))
            info.create_system = 3
            info.external_attr = ((0o100755 if rel == "gradlew" else 0o100644) << 16)
            info.compress_type = zipfile.ZIP_DEFLATED
            output.writestr(info, path.read_bytes())
    with zipfile.ZipFile(destination) as check:
        names = check.namelist()
        assert len(names) == len(set(names)), "Duplicate ZIP entry"
        assert check.testzip() is None, "ZIP CRC error"
        for name in names:
            rel = PurePosixPath(name)
            assert not rel.is_absolute() and ".." not in rel.parts, name
            assert not BLOCKED_PARTS.intersection(rel.parts), name
            assert rel.suffix.lower() not in BLOCKED_EXT, name
            assert rel.name not in BLOCKED_NAMES, name


def old_artifacts() -> dict[Path, str]:
    manifest = ROOT / "dist/release-manifest.json"
    original = json.loads(manifest.read_text(encoding="utf-8"))
    preserved = {manifest: sha256(manifest)}
    sums = ROOT / "dist/SHA256SUMS.txt"
    preserved[sums] = sha256(sums)
    for row in original["artifacts"]:
        path = ROOT / "dist" / row["file"]
        digest = sha256(path)
        if path.stat().st_size != row["bytes"] or digest != row["sha256"]:
            raise ValueError(f"Historical release integrity mismatch: {path.name}")
        preserved[path] = digest
    return preserved


def main() -> None:
    if not APK.is_file() or sha256(APK) != EXPECTED_APK_SHA256:
        raise ValueError("Diagnostic APK is missing or differs from the reviewed release")
    source_inputs = inputs(SOURCE_ITEMS)
    client_inputs = inputs(CLIENT_ITEMS)
    preserved = old_artifacts()
    names = [
        f"VehicleBridge-phone-diagnostics-{VERSION}.apk",
        f"VehicleBridge-source-phone-{VERSION}.zip",
        f"VehicleBridge-phone-clients-{VERSION}.zip",
        "PHONE-CONNECTION.md", "VALIDATION-PHONE-0.1.0.md",
        "SHA256SUMS.txt", "release-manifest.json",
    ]
    if OUT.exists() and any(OUT.iterdir()):
        raise FileExistsError(f"Output directory is not empty; choose a new release revision: {OUT}")
    OUT.mkdir(parents=True, exist_ok=True)
    shutil.copy2(APK, OUT / names[0])
    zip_source(OUT / names[1], source_inputs)
    zip_source(OUT / names[2], client_inputs)
    for name in names[3:5]:
        shutil.copy2(ROOT / name, OUT / name)
    artifacts = [
        {"file": name, "bytes": (OUT / name).stat().st_size, "sha256": sha256(OUT / name)}
        for name in names[:5]
    ]
    with (OUT / names[5]).open("x", encoding="utf-8", newline="\n") as output:
        output.write("".join(f"{row['sha256']}  {row['file']}\n" for row in artifacts))
    manifest = {
        "version": VERSION,
        "releaseKind": "phone-foreground-ble-diagnostics",
        "android": {"applicationId": "com.vehiclebridge.diagnostics", "versionCode": 1, "minSdk": 26, "targetSdk": 35},
        "ios": {"minimumOS": "16.0", "delivery": "unsigned-source", "compiled": False},
        "vehicleControlImplemented": False,
        "sourceFiles": len(source_inputs),
        "clientFiles": len(client_inputs),
        "artifacts": artifacts,
    }
    with (OUT / names[6]).open("x", encoding="utf-8", newline="\n") as output:
        output.write(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")
    for path, original in preserved.items():
        assert sha256(path) == original, f"Historical release changed: {path}"
    print(json.dumps({"dist": str(OUT), "historicalReleaseUnchanged": True, **manifest}, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
