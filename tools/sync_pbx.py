#!/usr/bin/env python3
"""Precisely add missing Swift sources to the Xcode project and drop explicitly named stale ones."""
from pathlib import Path
import re

ROOT = Path(r"D:\RJ\AI\AIII\vehicle-bridge")
PROJECT = ROOT / "ios" / "VehicleBridge.xcodeproj" / "project.pbxproj"
SRC = ROOT / "ios" / "VehicleBridge"

# Stale files to drop from membership (deleted on disk).
STALE = {"DmTabs.swift"}

text = PROJECT.read_text(encoding="utf-8")

# --- Remove stale entries ---
for name in STALE:
    m = re.search(rf"\b(A2[0-9A-F]{{22}})\s*/\* {re.escape(name)} \*/\s*=\s*\{{isa = PBXFileReference;", text)
    ref = m.group(1) if m else None
    bm = re.search(rf"\b(A1[0-9A-F]{{22}})\s*/\* {re.escape(name)} \*/\s*=\s*\{{isa = PBXBuildFile;", text)
    build = bm.group(1) if bm else None
    if ref:
        text = re.sub(rf"\t\t{ref}\s*/\* {re.escape(name)} \*/\s*=\s*\{{isa = PBXFileReference;[^\n]*\n", "", text)
        text = text.replace(f" {ref},", "")
    if build:
        text = re.sub(rf"\t\t{build}\s*/\* {re.escape(name)} \*/\s*=\s*\{{isa = PBXBuildFile;[^\n]*\n", "", text)
        text = text.replace(f" {build},", "")

# --- Add missing .swift on disk ---
disk = {p.name for p in SRC.glob("*.swift")}
present = {m.group(1) for m in re.finditer(r"path = ([A-Za-z0-9_-]+\.swift);", text)}
missing = sorted(disk - present)

refs = set(re.findall(r"\bA2[0-9A-F]{22}\b", text))
next_ref = max(int(r[-2:], 16) for r in refs) + 1
builds = set(re.findall(r"\bA1[0-9A-F]{22}\b", text))
next_build = max(int(b[-2:], 16) for b in builds) + 1

added = []
for name in missing:
    r = f"A2{0:022X}"[:-2] + f"{next_ref:02X}"; next_ref += 1
    b = f"A1{0:022X}"[:-2] + f"{next_build:02X}"; next_build += 1
    text = text.replace(
        "/* End PBXBuildFile section */",
        f"\t\t{b} /* {name} */ = {{isa = PBXBuildFile; fileRef = {r} /* {name} */; }};\n/* End PBXBuildFile section */", 1)
    text = text.replace(
        "/* End PBXFileReference section */",
        f'\t\t{r} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {name}; sourceTree = "<group>"; }};\n/* End PBXFileReference section */', 1)
    added.append((name, r, b))

if added:
    gm = " A40000000000000000000003,); path = VehicleBridge;"
    assert gm in text, "group marker"
    text = text.replace(gm, "".join(f" {r}," for _, r, _ in added) + gm, 1)
    pm = " A1000000000000000000004C,); runOnlyForDeploymentPostprocessing = 0; };"
    assert pm in text, "sources marker"
    text = text.replace(pm, "".join(f" {b}," for _, _, b in added) + pm, 1)

PROJECT.write_text(text, encoding="utf-8")
print(f"stale removed: {sorted(STALE)}")
print(f"added: {[a[0] for a in added]}")
