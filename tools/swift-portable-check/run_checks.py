#!/usr/bin/env python3
"""Actual Swift compile/run checks. Writes only below this script's directory."""
from __future__ import annotations
import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import shlex
import subprocess
import time

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
SOURCE = REPO / "ios" / "VehicleBridge"
LOGS = HERE / "logs"
GENERATED = HERE / "generated"
BIN = HERE / "bin"
for path in (LOGS, GENERATED, BIN):
    path.mkdir(parents=True, exist_ok=True)

parser = argparse.ArgumentParser()
parser.add_argument("--swiftc", default=str(HERE / "toolchain" / "usr" / "bin" / "swiftc"))
args = parser.parse_args()
# Preserve the swiftc basename: resolving the official swiftc -> swift-driver
# symlink changes argv[0] and makes Swift reject its driver invocation name.
SWIFTC = str(Path(args.swiftc).absolute())
MANIFEST: dict = {"started_at": datetime.now(timezone.utc).isoformat(), "swiftc": SWIFTC, "language_mode": "Swift 5 (matches SWIFT_VERSION=5.0 in Xcode project)", "scope": "Linux Foundation compilation/runtime only; no iOS SDK/UI/Network/CoreBluetooth/Keychain execution", "steps": [], "source_sha256": {}}

def remember(path: Path):
    relative = str(path.relative_to(REPO))
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    previous = MANIFEST["source_sha256"].get(relative)
    if previous is not None and previous != digest:
        raise RuntimeError(f"Source changed during this run: {relative}")
    MANIFEST["source_sha256"][relative] = digest


def save():
    (HERE / "results.json").write_text(json.dumps(MANIFEST, indent=2), encoding="utf-8")


def run(name: str, command: list[str], *, timeout: int = 240, expected_failure: bool = False) -> bool:
    print(f"START {name}: {shlex.join(command)}", flush=True)
    start = time.monotonic()
    try:
        process = subprocess.run(command, cwd=REPO, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=timeout)
        status, output = process.returncode, process.stdout
    except subprocess.TimeoutExpired as error:
        status, output = 124, str(error.stdout or "") + "\nTimeoutExpired\n"
    logfile = LOGS / (name + ".log")
    logfile.write_text("$ " + shlex.join(command) + "\n\n" + output + f"\n[exit code: {status}]\n", encoding="utf-8")
    item = {"name": name, "command": command, "exit_code": status, "seconds": round(time.monotonic() - start, 3), "log": str(logfile.relative_to(HERE)), "expected_platform_failure": expected_failure, "result": "PASS" if status == 0 else ("PLATFORM_LIMITATION" if expected_failure else "FAIL")}
    MANIFEST["steps"].append(item)
    save()
    print(f"{item['result']} {name} ({item['seconds']}s, exit {status})", flush=True)
    if output:
        print(output[-12000:], flush=True)
    return status == 0


def compile_and_run(name: str, sources: list[Path], *, extra: list[str] | None = None, arguments: list[str] | None = None, expected_failure: bool = False):
    for source in sources:
        remember(source)
    executable = BIN / name
    compiled = run(name + "-compile", [SWIFTC, "-swift-version", "5", "-O", "-parse-as-library", *map(str, sources), *(extra or []), "-o", str(executable)], expected_failure=expected_failure)
    if compiled:
        run(name + "-run", [str(executable), *(arguments or [])])


run("swift-version", [SWIFTC, "--version"])
models = SOURCE / "Models.swift"
mqtt = SOURCE / "MQTTClient.swift"
pairing = SOURCE / "HeadUnitPairing.swift"
local = SOURCE / "LocalTCPFrames.swift"
dk = SOURCE / "VerifiedDkProtocol.swift"
remember(models)
run("models-typecheck", [SWIFTC, "-swift-version", "5", "-typecheck", str(models)])
remember(mqtt)
run("mqtt-original-typecheck", [SWIFTC, "-swift-version", "5", "-typecheck", str(models), str(mqtt)], expected_failure=True)

# A byte-identical suffix from production is used to exercise pure MQTT logic.
# We do not stub Combine/Network or modify the codec. The original failure remains.
raw = mqtt.read_bytes()
marker = b"enum MQTTError: LocalizedError {"
assert raw.count(marker) == 1, "Production declaration boundary changed"
start = raw.index(marker)
excerpt = raw[start:]
assert b"import " not in excerpt
extracted = GENERATED / "MQTTFoundationExtract.swift"
extracted.write_bytes(b"import Foundation\n\n" + excerpt)
MANIFEST["mqtt_extraction"] = {"source": str(mqtt.relative_to(REPO)), "source_start_line": raw[:start].count(b"\n") + 1, "source_end_line": len(raw.splitlines()), "source_sha256": hashlib.sha256(raw).hexdigest(), "byte_identical_suffix_sha256": hashlib.sha256(excerpt).hexdigest(), "generated_sha256": hashlib.sha256(extracted.read_bytes()).hexdigest(), "changes": "Prefix only: import Foundation and blank line; production MQTTError/MQTTInFlight/MQTTWire suffix copied byte-for-byte"}
save()
compile_and_run("mqtt-contracts", [models, extracted, REPO / "tools" / "MqttIOSContractTest.swift"])
compile_and_run("local-frames", [local, REPO / "tools" / "LocalHeadUnitLinkTest.swift"])
compile_and_run("headunit-pairing", [models, extracted, pairing, HERE / "HeadUnitPairingPortableTest.swift"])

# The raw production CommonCrypto implementation is compiled as-is, with no shim.
auth_vectors = REPO / "protocol-lab" / "java" / "tests" / "vectors" / "golden-frames.properties"
wire_vectors = REPO / "protocol-lab" / "dk-wire" / "tests" / "wire-vectors.properties"
compile_and_run("verified-dk-original", [dk, REPO / "tools" / "VerifiedDkProtocolTest.swift"], arguments=[str(auth_vectors), str(wire_vectors)], expected_failure=True)

codec_c = SOURCE / "WatchCloudCodec.c"
codec_h = SOURCE / "WatchCloudCodec.h"
for path in (codec_c, codec_h, SOURCE / "WatchCloudProgram.inc", SOURCE / "WatchCloudTables.inc"):
    remember(path)
obj = BIN / "WatchCloudCodec.o"
if run("watchcloud-c-compile", ["gcc", "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror", "-pedantic", "-c", str(codec_c), "-o", str(obj)]):
    compile_and_run("watchcloud-native", [SOURCE / "WatchCloudNative.swift", REPO / "tools" / "WatchCloudNativeTest.swift"], extra=["-import-objc-header", str(codec_h), str(obj)])

# Syntax-only checks remain distinct from typechecking/building the Apple app.
syntax_sources = sorted(SOURCE.glob("*.swift"))
for path in syntax_sources:
    remember(path)
run("all-ios-swift-syntax-only", [SWIFTC, "-frontend", "-parse", *map(str, syntax_sources)], timeout=120)

changes = []
for relative, expected in list(MANIFEST["source_sha256"].items()):
    current = hashlib.sha256((REPO / relative).read_bytes()).hexdigest()
    if current != expected:
        changes.append({"path": relative, "before": expected, "after": current})
MANIFEST["source_changed_during_run"] = changes
MANIFEST["completed_at"] = datetime.now(timezone.utc).isoformat()
MANIFEST["unexpected_failures"] = [step["name"] for step in MANIFEST["steps"] if step["result"] == "FAIL"]
MANIFEST["overall"] = "PASS_WITH_PLATFORM_LIMITATIONS" if not MANIFEST["unexpected_failures"] and not changes else "FAIL"
save()
print(json.dumps({k: MANIFEST[k] for k in ["overall", "unexpected_failures", "source_changed_during_run"]}, indent=2), flush=True)
raise SystemExit(0 if MANIFEST["overall"] == "PASS_WITH_PLATFORM_LIMITATIONS" else 1)
