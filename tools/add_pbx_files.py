#!/usr/bin/env python3
"""Add new Swift files to the Xcode project (PBXBuildFile, PBXFileReference, group, Sources phase)."""
from pathlib import Path

PROJECT = Path(r"D:\RJ\AI\AIII\vehicle-bridge\ios\VehicleBridge.xcodeproj\project.pbxproj")

NEW_FILES = ["DmTheme.swift", "DmVehicleView.swift", "DmSubviews.swift", "DmTabs.swift"]

# Deterministic 24-hex IDs in the existing A1.../A2... namespaces.
BUILD_BASE = 0x51  # A1...51 upward
REF_BASE = 0x51    # A2...51 upward


def hid(base: int, n: int) -> str:
    # A1 or A2 prefix + 22 hex digits, keeping the trailing 2 digits == n
    prefix = "A1" if base == 1 else "A2"
    return f"{prefix}{0:022X}"[:22] + f"{n:02X}"


def ref_id(n: int) -> str:
    return f"A2{0:022X}"[:-2] + f"{n:02X}"


def build_id(n: int) -> str:
    return f"A1{0:022X}"[:-2] + f"{n:02X}"


text = PROJECT.read_text(encoding="utf-8")

for i, name in enumerate(NEW_FILES):
    r = ref_id(REF_BASE + i)
    b = build_id(BUILD_BASE + i)
    comment = f" /* {name} */"

    # PBXBuildFile
    build_line = f"\t\t{b}{comment} = {{isa = PBXBuildFile; fileRef = {r}{comment}; }};\n"
    assert build_line not in text, f"already present build {name}"
    text = text.replace(
        "/* End PBXBuildFile section */",
        build_line + "/* End PBXBuildFile section */",
        1,
    )

    # PBXFileReference
    ref_line = f"\t\t{r}{comment} = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {name}; sourceTree = \"<group>\"; }};\n"
    assert ref_line not in text, f"already present ref {name}"
    text = text.replace(
        "/* End PBXFileReference section */",
        ref_line + "/* End PBXFileReference section */",
        1,
    )

# Add to group children (before the Key group id A40000000000000000000003)
new_children = " ".join(ref_id(REF_BASE + i) for i in range(len(NEW_FILES)))
group_marker = "A40000000000000000000003,); path = VehicleBridge;"
assert text.count(group_marker) == 1, "group marker not unique"
text = text.replace(
    group_marker,
    new_children + ", " + group_marker,
    1,
)

# Add to Sources build phase
new_sources = " ".join(build_id(BUILD_BASE + i) for i in range(len(NEW_FILES)))
phase_marker = "runOnlyForDeploymentPostprocessing = 0; };"
# There are 4 phases; Sources phase ends with A1...4C line right before it.
sources_tail = "A1000000000000000000004C,); runOnlyForDeploymentPostprocessing = 0; };"
assert text.count(sources_tail) == 1, "sources tail not unique"
text = text.replace(
    sources_tail,
    "A1000000000000000000004C, " + new_sources + ",); runOnlyForDeploymentPostprocessing = 0; };",
    1,
)

PROJECT.write_text(text, encoding="utf-8")
print(f"Added {len(NEW_FILES)} files to project.")
for i, name in enumerate(NEW_FILES):
    print(f"  {ref_id(REF_BASE + i)} / {build_id(BUILD_BASE + i)}  {name}")
