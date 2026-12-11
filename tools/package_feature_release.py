#!/usr/bin/env python3
"""Package this feature revision without overwriting earlier releases or exporting keys.

Run after the documented build/checks. --verify compares the published archives,
APKs, checksum ledger and historical manifests; it does not rerun a build.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import shutil
import zipfile

ROOT = Path(__file__).resolve().parents[1]
VERSION = "0.2.0"
OUT = ROOT / "dist" / f"feature-integration-{VERSION}"
DOCS = ["README.md", "PHONE-CONNECTION.md", "FEATURE-STATUS.md", "VALIDATION-FEATURE-0.2.0.md", "protocol.md"]
SOURCE_ITEMS = DOCS + [
    "build.gradle", "settings.gradle", "gradlew", "gradlew.bat", "gradle/wrapper",
    "app/build.gradle", "app/proguard-rules.pro", "app/src",
    "phone-diagnostics/build.gradle", "phone-diagnostics/README.md", "phone-diagnostics/src",
    "web-viewer", "ios", "broker", "protocol-lab", "tools",
]
CLIENT_ITEMS = DOCS + ["phone-diagnostics/README.md", "web-viewer", "ios", "broker", "protocol-lab", "tools"]
APKS = {
    "VehicleBridge-collector-1.1.0.apk": ROOT / "app/build/outputs/apk/release/app-release.apk",
    "VehicleBridge-phone-key-0.2.0.apk": ROOT / "phone-diagnostics/build/outputs/apk/release/phone-diagnostics-release.apk",
}
BLOCKED_PARTS = {"build", ".gradle", ".git", "dist", "__pycache__", "node_modules", "xcuserdata", ".idea", "deps"}
BLOCKED_EXT = {".jks", ".keystore", ".p12", ".pfx", ".pem", ".key", ".mobileprovision", ".class", ".pyc", ".apk", ".ipa"}
BLOCKED_NAMES = {"local.properties", ".DS_Store", ".env", "signing.properties"}


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def inputs(items: list[str]) -> list[tuple[Path, str]]:
    found: dict[str, Path] = {}
    for item in items:
        source = ROOT / item
        require(source.exists(), f"Missing source input: {item}")
        candidates = [source] if source.is_file() else sorted(source.rglob("*"))
        for path in candidates:
            rel = path.relative_to(ROOT)
            if BLOCKED_PARTS.intersection(rel.parts) or path.name in BLOCKED_NAMES:
                continue
            if rel.parts[:2] == ("ios", "tools") and path.name.startswith("_"):
                continue  # One-shot integration generators are not build inputs.
            if not path.is_file():
                continue
            require(not path.is_symlink(), f"Symlink in source input: {rel}")
            require(path.suffix.lower() not in BLOCKED_EXT, f"Excluded source input: {rel}")
            require(path.suffix.lower() != ".jar" or rel.as_posix() == "gradle/wrapper/gradle-wrapper.jar", f"Unexpected jar: {rel}")
            path.resolve().relative_to(ROOT.resolve())
            found[rel.as_posix()] = path
    return [(path, rel) for rel, path in sorted(found.items())]


def historical() -> dict[str, str]:
    result = {}
    for base in (ROOT / "dist", ROOT / "dist/phone-diagnostics-0.1.0"):
        manifest_path = base / "release-manifest.json"
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        for row in manifest["artifacts"]:
            path = base / row["file"]
            require(path.stat().st_size == row["bytes"] and sha(path) == row["sha256"], f"Historical artifact mismatch: {path.name}")
            result[path.relative_to(ROOT).as_posix()] = row["sha256"]
        for name in ("release-manifest.json", "SHA256SUMS.txt"):
            path = base / name
            result[path.relative_to(ROOT).as_posix()] = sha(path)
    return result


def check_zip(path: Path, files: list[tuple[Path, str]]) -> int:
    expected = {"VehicleBridge/" + rel: source for source, rel in files}
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        require(len(names) == len(set(names)) and set(names) == set(expected), f"Archive input set mismatch: {path.name}")
        require(archive.testzip() is None, f"Archive CRC mismatch: {path.name}")
        for name in names:
            relative = PurePosixPath(name)
            require(not relative.is_absolute() and ".." not in relative.parts, f"Invalid archive path: {name}")
            require(hashlib.sha256(archive.read(name)).hexdigest() == sha(expected[name]), f"Archive differs from source: {name}")
    return len(expected)


def write_zip(destination: Path, files: list[tuple[Path, str]]) -> None:
    with zipfile.ZipFile(destination, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for source, rel in files:
            info = zipfile.ZipInfo("VehicleBridge/" + rel, date_time=(2026, 1, 1, 0, 0, 0))
            info.create_system = 3
            info.external_attr = (0o100755 if rel == "gradlew" else 0o100644) << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(info, source.read_bytes())
    check_zip(destination, files)


def verify() -> dict:
    source_files = inputs(SOURCE_ITEMS)
    client_files = inputs(CLIENT_ITEMS)
    preserved = historical()
    manifest = json.loads((OUT / "release-manifest.json").read_text(encoding="utf-8"))
    require(manifest["version"] == VERSION, "Revision mismatch")
    require(manifest["ios"]["compiled"] is False and manifest["ios"]["cloudPackaged"] is False, "iOS delivery scope mismatch")
    require(manifest["realVehicleVerified"] is False, "Hardware verification scope mismatch")
    require(manifest["historicalArtifacts"] == preserved, "Historical snapshot mismatch")
    sums = []
    for row in manifest["artifacts"]:
        name = row["file"]
        require(PurePosixPath(name).name == name and "\\" not in name, f"Invalid artifact filename: {name}")
        path = OUT / name
        require(path.stat().st_size == row["bytes"] and sha(path) == row["sha256"], f"Artifact mismatch: {name}")
        sums.append(f"{row['sha256']}  {name}\n")
    require((OUT / "SHA256SUMS.txt").read_text(encoding="utf-8") == "".join(sums), "Checksum ledger mismatch")
    for name, source in APKS.items():
        require(sha(OUT / name) == sha(source), f"APK differs from final build: {name}")
    source_count = check_zip(OUT / f"VehicleBridge-source-feature-{VERSION}.zip", source_files)
    client_count = check_zip(OUT / f"VehicleBridge-phone-clients-feature-{VERSION}.zip", client_files)
    require(manifest["sourceFiles"] == source_count and manifest["clientFiles"] == client_count, "Source count mismatch")
    for name in DOCS:
        require(sha(OUT / name) == sha(ROOT / name), f"Document mismatch: {name}")
    return {"status": "PASS", "artifacts": len(manifest["artifacts"]), "sourceFiles": source_count,
            "clientFiles": client_count, "historicalArtifactsAndLedgers": len(preserved), "dist": str(OUT)}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    if args.verify:
        print(json.dumps(verify(), ensure_ascii=False, indent=2))
        return
    require(not OUT.exists() or not any(OUT.iterdir()), f"Output already exists; select a new revision: {OUT}")
    preserved = historical()
    source_files, client_files = inputs(SOURCE_ITEMS), inputs(CLIENT_ITEMS)
    for name, path in APKS.items():
        require(path.is_file(), f"Build APK first: {name}")
    OUT.mkdir(parents=True, exist_ok=True)
    for name, path in APKS.items():
        shutil.copy2(path, OUT / name)
    source_name = f"VehicleBridge-source-feature-{VERSION}.zip"
    client_name = f"VehicleBridge-phone-clients-feature-{VERSION}.zip"
    write_zip(OUT / source_name, source_files)
    write_zip(OUT / client_name, client_files)
    for name in DOCS:
        shutil.copy2(ROOT / name, OUT / name)
    names = list(APKS) + [source_name, client_name] + DOCS
    rows = [{"file": name, "bytes": (OUT / name).stat().st_size, "sha256": sha(OUT / name)} for name in names]
    manifest = {
        "version": VERSION, "releaseKind": "feature-integration-test-build",
        "collector": {"applicationId": "com.vehiclebridge.collector", "versionName": "1.1.0", "versionCode": 2},
        "androidPhone": {"applicationId": "com.vehiclebridge.diagnostics", "versionName": VERSION, "versionCode": 2},
        "ios": {"minimumOS": "16.0", "delivery": "unsigned-source", "compiled": False, "cloudPackaged": False},
        "realVehicleVerified": False, "automaticVehicleCommandsEnabled": False,
        "sourceFiles": len(source_files), "clientFiles": len(client_files),
        "historicalArtifacts": preserved, "artifacts": rows,
    }
    with (OUT / "release-manifest.json").open("x", encoding="utf-8", newline="\n") as file:
        file.write(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")
    with (OUT / "SHA256SUMS.txt").open("x", encoding="utf-8", newline="\n") as file:
        file.write("".join(f"{row['sha256']}  {row['file']}\n" for row in rows))
    require(historical() == preserved, "Historical release changed during packaging")
    print(json.dumps(verify(), ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
