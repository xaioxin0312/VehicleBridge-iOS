#!/usr/bin/env python3
"""Add new Swift files to the Xcode project, with correct comma separation."""
from pathlib import Path
import sys

PROJECT = Path(r"D:\RJ\AI\AIII\vehicle-bridge\ios\VehicleBridge.xcodeproj\project.pbxproj")

# Usage: python add_pbx_files.py File1.swift File2.swift ...
NEW_FILES = sys.argv[1:]
if not NEW_FILES:
    raise SystemExit("pass file names")

text = PROJECT.read_text(encoding="utf-8")

# Find the highest existing A2...NN reference id to allocate after it.
import re
ref_ids = set(re.findall(r"\bA2[0-9A-F]{22}\b", text))
next_ref = max(int(i[-2:], 16) for i in ref_ids) + 1
build_ids = set(re.findall(r"\bA1[0-9A-F]{22}\b", text))
next_build = max(int(i[-2:], 16) for i in build_ids) + 1

added = []
for name in NEW_FILES:
    if f"path = {name};" in text:
        print(f"  skip (already present): {name}")
        continue
    r = f"A2{0:022X}"[:-2] + f"{next_ref:02X}"
    b = f"A1{0:022X}"[:-2] + f"{next_build:02X}"
    next_ref += 1
    next_build += 1
    comment = f" /* {name} */"

    text = text.replace(
        "/* End PBXBuildFile section */",
        f"\t\t{b}{comment} = {{isa = PBXBuildFile; fileRef = {r}{comment}; }};\n/* End PBXBuildFile section */",
        1,
    )
    text = text.replace(
        "/* End PBXFileReference section */",
        f"\t\t{r}{comment} = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {name}; sourceTree = \"<group>\"; }};\n/* End PBXFileReference section */",
        1,
    )
    added.append((name, r, b))

if not added:
    print("nothing to add")
    raise SystemExit(0)

# Insert children with commas (before the Key group reference).
group_marker = " A40000000000000000000003,); path = VehicleBridge;"
assert text.count(group_marker) == 1, "group marker"
children = "".join(f" {r}," for _, r, _ in added)
text = text.replace(group_marker, children + group_marker, 1)

# Insert into Sources phase with commas.
phase_marker = " A1000000000000000000004C,); runOnlyForDeploymentPostprocessing = 0; };"
if phase_marker not in text:
    # Fall back: find the Sources phase and append before its closing.
    m = re.search(r"(A30000000000000000000003 /\* Sources \*/ = \{isa = PBXSourcesBuildPhase;[^\n]*?files = \()", text)
    assert m, "sources phase"
    tail_marker = "); runOnlyForDeploymentPostprocessing = 0; };"
    start = m.end()
    end = text.index(tail_marker, start)
    seg = text[start:end]
    text = text[:start] + seg + "".join(f" {b}," for _, _, b in added) + text[end:]
else:
    sources = "".join(f" {b}," for _, _, b in added)
    text = text.replace(
        phase_marker,
        sources + phase_marker,
        1,
    )

PROJECT.write_text(text, encoding="utf-8")
print(f"Added {len(added)} file(s):")
for name, r, b in added:
    print(f"  {r} / {b}  {name}")
