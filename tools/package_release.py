#!/usr/bin/env python3
"""Package the reviewed source tree and final APK without local caches or keys."""
from __future__ import annotations
import hashlib
import json
from pathlib import Path
import shutil
import zipfile

ROOT = Path(__file__).resolve().parents[1]
DIST = ROOT / "dist"
VERSION = "1.0.0"
APK = ROOT / "app/build/outputs/apk/release/app-release.apk"
SOURCE_ITEMS = [
    "README.md", "VALIDATION.md", "protocol.md", "build.gradle", "settings.gradle",
    "gradlew", "gradlew.bat", "gradle/wrapper/gradle-wrapper.jar",
    "gradle/wrapper/gradle-wrapper.properties", "app/build.gradle", "app/proguard-rules.pro",
    "app/src", "web-viewer", "ios", "broker", "tools/package_release.py", "tools/check_structure.py",
]
EXCLUDE_PARTS = {"build", ".gradle", ".git", "dist", "__pycache__", ".DS_Store", "xcuserdata"}


def files_for(item: str):
    path = ROOT / item
    if not path.exists():
        raise FileNotFoundError(f"Missing release input: {item}")
    paths = [path] if path.is_file() else sorted(path.rglob("*"))
    for candidate in paths:
        if not candidate.is_file():
            continue
        rel = candidate.relative_to(ROOT)
        if EXCLUDE_PARTS.intersection(rel.parts):
            continue
        if candidate.suffix.lower() in {".jks", ".keystore", ".p12", ".mobileprovision"}:
            raise RuntimeError(f"Signing material in source inputs: {rel}")
        yield candidate, rel.as_posix()


def archive(name: str, items: list[str]):
    destination = DIST / name
    included = set()
    with zipfile.ZipFile(destination, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as output:
        for item in items:
            for candidate, rel in files_for(item):
                if rel in included:
                    continue
                included.add(rel)
                # POSIX executable bit for the Unix wrapper; otherwise ordinary source files.
                info = zipfile.ZipInfo("VehicleBridge/" + rel, date_time=(2026, 1, 1, 0, 0, 0))
                info.create_system = 3
                info.external_attr = ((0o100755 if rel == "gradlew" else 0o100644) << 16)
                info.compress_type = zipfile.ZIP_DEFLATED
                output.writestr(info, candidate.read_bytes())
    with zipfile.ZipFile(destination) as check:
        if check.testzip() is not None:
            raise RuntimeError(f"Archive failed CRC verification: {name}")
    return destination


def main():
    if not APK.is_file():
        raise FileNotFoundError("Build the signed release APK before packaging")
    DIST.mkdir(exist_ok=True)
    apk_dest = DIST / f"VehicleBridge-collector-{VERSION}.apk"
    shutil.copy2(APK, apk_dest)
    source = archive(f"VehicleBridge-source-{VERSION}.zip", SOURCE_ITEMS)
    clients = archive(f"VehicleBridge-phone-clients-{VERSION}.zip", ["README.md", "VALIDATION.md", "protocol.md", "web-viewer", "ios", "broker"])
    guide = DIST / "VehicleBridge-install-guide.md"
    shutil.copy2(ROOT / "README.md", guide)
    validation = DIST / "VALIDATION.md"
    shutil.copy2(ROOT / "VALIDATION.md", validation)
    key = ROOT / "vehiclebridge-release.jks"
    signing = DIST / f"VehicleBridge-signing-backup-{VERSION}.zip"
    with zipfile.ZipFile(signing, "w", compression=zipfile.ZIP_DEFLATED) as output:
        output.write(key, "vehiclebridge-release.jks")
        output.writestr("SIGNING-README.txt", "Vehicle Bridge local release signing backup.\nAlias: vehiclebridge\nStore password: vehiclebridge\nKey password: vehiclebridge\nPreserve this private key separately from public source packages. It signs updates compatible with this release.\n")
    with zipfile.ZipFile(signing) as check:
        if check.testzip() is not None:
            raise RuntimeError("Signing archive failed CRC verification")
    outputs = [apk_dest, source, clients, guide, validation, signing]
    manifest = []
    for path in outputs:
        manifest.append({"file": path.name, "bytes": path.stat().st_size, "sha256": hashlib.sha256(path.read_bytes()).hexdigest()})
    (DIST / "SHA256SUMS.txt").write_text("".join(f"{row['sha256']}  {row['file']}\n" for row in manifest), encoding="utf-8")
    (DIST / "release-manifest.json").write_text(json.dumps({"version": VERSION, "artifacts": manifest}, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"dist": str(DIST), "artifacts": manifest}, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
