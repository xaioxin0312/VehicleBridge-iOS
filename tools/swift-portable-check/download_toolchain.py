#!/usr/bin/env python3
"""Download the official Swift archive in bounded HTTP ranges; never installs it."""
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import json
from pathlib import Path
import subprocess
import time

ROOT = Path(__file__).resolve().parent
URL = "https://download.swift.org/swift-6.0.3-release/ubuntu2404/swift-6.0.3-RELEASE/swift-6.0.3-RELEASE-ubuntu24.04.tar.gz"
SIZE = 783_919_592
NAME = URL.rsplit("/", 1)[1]
PARTS = ROOT / "downloads" / "parts"
PARTS.mkdir(parents=True, exist_ok=True)
LOG = ROOT / "logs" / "toolchain-download.json"
COUNT = 16

def download_part(number: int):
    start = SIZE * number // COUNT
    end = SIZE * (number + 1) // COUNT - 1
    target = PARTS / f"{number:02d}.part"
    headers = PARTS / f"{number:02d}.headers"
    if target.exists() and target.stat().st_size == end - start + 1:
        return {"part": number, "bytes": target.stat().st_size, "reused": True}
    command = ["curl", "--location", "--fail", "--silent", "--show-error", "--connect-timeout", "30", "--max-time", "1200", "--range", f"{start}-{end}", "--dump-header", str(headers), "--output", str(target), URL]
    began = time.monotonic()
    result = subprocess.run(command, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
    status = {"part": number, "start": start, "end": end, "command": command, "returncode": result.returncode, "stderr": result.stderr, "seconds": round(time.monotonic() - began, 3), "bytes": target.stat().st_size if target.exists() else 0}
    if result.returncode != 0 or status["bytes"] != end - start + 1:
        raise RuntimeError(json.dumps(status))
    header_text = headers.read_text(encoding="utf-8", errors="replace").lower()
    expected_range = f"content-range: bytes {start}-{end}/{SIZE}"
    if expected_range not in header_text:
        raise RuntimeError(f"Part {number}: expected exact Content-Range {expected_range}")
    return status

started = time.time()
results = []
try:
    with ThreadPoolExecutor(max_workers=COUNT) as pool:
        for future in as_completed([pool.submit(download_part, n) for n in range(COUNT)]):
            result = future.result()
            results.append(result)
            LOG.write_text(json.dumps({"url": URL, "expected_bytes": SIZE, "parts": results}, indent=2), encoding="utf-8")
            print(f"Downloaded part {result['part']:02d}: {result['bytes']} bytes", flush=True)
    archive = ROOT / "downloads" / (NAME + ".complete")
    digest = hashlib.sha256()
    with archive.open("wb") as output:
        for number in range(COUNT):
            with (PARTS / f"{number:02d}.part").open("rb") as source:
                while chunk := source.read(1024 * 1024):
                    output.write(chunk)
                    digest.update(chunk)
    assert archive.stat().st_size == SIZE
    manifest = {"url": URL, "listing_url": "https://www.swift.org/install/linux/ubuntu/24_04/", "bytes": SIZE, "sha256": digest.hexdigest(), "archive": str(archive), "elapsed_seconds": round(time.time() - started, 3), "parts": sorted(results, key=lambda x: x["part"])}
    LOG.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    print(json.dumps({k: v for k, v in manifest.items() if k != "parts"}, indent=2), flush=True)
except Exception as error:
    LOG.write_text(json.dumps({"url": URL, "expected_bytes": SIZE, "parts": results, "error": str(error)}, indent=2), encoding="utf-8")
    raise
