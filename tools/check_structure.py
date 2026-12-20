"""Check current project membership and portable build inputs, without compiling iOS."""
from pathlib import Path
import plistlib
import re

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "ios"
SOURCE = IOS / "VehicleBridge"
project = (IOS / "VehicleBridge.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
clean = re.sub(r"/\*.*?\*/", "", project, flags=re.S)
definitions = re.findall(r"\b([A-F0-9]{24})\s*=\s*\{", clean)
references = set(re.findall(r"\b[A-F0-9]{24}\b", clean))
assert not references - set(definitions), sorted(references - set(definitions))


def records(kind):
    match = re.search(r"/\* Begin " + kind + r" section \*/(.*?)/\* End " + kind + r" section \*/", project, re.S)
    assert match, kind
    section = re.sub(r"/\*.*?\*/", "", match.group(1), flags=re.S)
    rows = re.findall(r"\b([A-F0-9]{24})\s*=\s*\{(.*?)\};", section, re.S)
    assert len(rows) == len(dict(rows)), "Duplicate PBX IDs: " + kind
    return dict(rows)


def field(body, key, default=None):
    match = re.search(r"\b" + re.escape(key) + r"\s*=\s*(?:\"([^\"]*)\"|([^;]+));", body)
    return (match.group(1) if match.group(1) is not None else match.group(2)).strip() if match else default


def identifiers(body, key):
    match = re.search(r"\b" + re.escape(key) + r"\s*=\s*\((.*?)\);", body, re.S)
    assert match, key
    return re.findall(r"\b[A-F0-9]{24}\b", match.group(1))


files = records("PBXFileReference")
groups = records("PBXGroup")
build_files = records("PBXBuildFile")
main = re.search(r"\bmainGroup\s*=\s*([A-F0-9]{24});", clean)
assert main
resolved = {}
visited = set()


def walk(group_id, base):
    assert group_id not in visited, "Multiple parents or group cycle: " + group_id
    visited.add(group_id)
    body = groups[group_id]
    assert field(body, "sourceTree") == "<group>"
    path = base / field(body, "path", "")
    for child in identifiers(body, "children"):
        if child in groups:
            walk(child, path)
        else:
            assert child in files, child
            assert child not in resolved, "Multiple file parents: " + child
            reference = files[child]
            tree = field(reference, "sourceTree")
            if tree == "<group>":
                target = path / field(reference, "path")
                assert target.is_file(), target
                resolved[child] = target.resolve()
            else:
                assert tree in {"SDKROOT", "BUILT_PRODUCTS_DIR"}, tree
                resolved[child] = None


walk(main.group(1), IOS)
assert set(resolved) == set(files), "Orphan PBX file references"
assert set(visited) == set(groups), "Orphan PBX groups"


def phase_paths(kind):
    result = []
    for phase in records(kind).values():
        for entry in identifiers(phase, "files"):
            assert entry in build_files, entry
            file_id = field(build_files[entry], "fileRef")
            assert file_id in resolved, file_id
            result.append((file_id, resolved[file_id]))
    assert len(result) == len(set(row[0] for row in result)), "Duplicate membership: " + kind
    return result


sources = phase_paths("PBXSourcesBuildPhase")
disk_sources = {path.resolve() for path in SOURCE.rglob("*") if path.suffix in {".swift", ".m", ".c"}}
assert {path for _, path in sources} == disk_sources, {
    "missing": sorted(str(path) for path in disk_sources - {path for _, path in sources}),
    "extra": sorted(str(path) for _, path in sources if path not in disk_sources),
}
resources = phase_paths("PBXResourcesBuildPhase")
assert (SOURCE / "KeyThirdPartyNotices.txt").resolve() in {path for _, path in resources}
frameworks = phase_paths("PBXFrameworksBuildPhase")
framework_names = {Path(field(files[file_id], "path")).name for file_id, _ in frameworks}
assert {"Foundation.framework", "UIKit.framework", "CoreBluetooth.framework", "Security.framework", "CoreLocation.framework", "UserNotifications.framework", "Network.framework", "CoreMotion.framework"} <= framework_names

info = plistlib.loads((SOURCE / "Info.plist").read_bytes())
assert info["CFBundlePackageType"] == "APPL"
assert info.get("NSBluetoothAlwaysUsageDescription", "").strip()
assert info.get("NSLocationWhenInUseUsageDescription", "").strip()
assert info.get("NSMotionUsageDescription", "").strip()
assert "bluetooth-central" in info.get("UIBackgroundModes", []), "Authenticated idle BLE notification link supports background delivery"
assert clean.count('SWIFT_OBJC_BRIDGING_HEADER = "VehicleBridge/VehicleBridge-Bridging-Header.h"') == 2
assert clean.count("CLANG_ENABLE_OBJC_ARC = YES") == 4
assert clean.count("GCC_C_LANGUAGE_STANDARD = c11") == 4
bridge = (SOURCE / "VehicleBridge-Bridging-Header.h").read_text(encoding="utf-8")
assert "CommonCrypto/CommonCryptor.h" in bridge and "CommonCrypto/CommonDigest.h" in bridge
assert "Assets.xcassets" not in project
assert "ContentUnavailableView" not in (SOURCE / "ContentView.swift").read_text(encoding="utf-8")
assert "file:///D:/" not in (ROOT / "gradle/wrapper/gradle-wrapper.properties").read_text(encoding="utf-8")
assert (ROOT / "gradle/wrapper/gradle-wrapper.jar").is_file()
assert (ROOT / "gradlew").is_file() and (ROOT / "gradlew.bat").is_file()
print(f"Structure checks: PASS ({len(sources)} source memberships, {len(frameworks)} frameworks, group-relative paths, resources, bridging header, Info.plist, Gradle wrapper)")
print("Source/project inspection only; no Swift, Objective-C, Xcode or iPhone compilation/execution performed.")
