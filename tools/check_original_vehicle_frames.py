"""Compare recovered 1111 builder contracts to production Swift and test fixtures.

This is a static evidence comparison, not Swift compilation or runtime execution.
The optional evidence path makes the check usable outside the original workspace.
"""
from pathlib import Path
import argparse
import hashlib
import json
import re

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", type=Path, default=ROOT.parent / "vehicle-app-review-20261208" / "decrypted-mqtt-review" / "mqtt-full-methods.txt")
    args = parser.parse_args()
    evidence = args.evidence.read_text(encoding="utf-8")
    models = (ROOT / "ios/VehicleBridge/Models.swift").read_text(encoding="utf-8")
    tests = (ROOT / "tools/MqttIOSContractTest.swift").read_text(encoding="utf-8")
    categories = [("energy", "a", "★★★能量更新★★★", 9),
                  ("vehicle", "b", "★★★车辆状态★★★", 20),
                  ("speed", "c", "★★★车速相关★★★", 7),
                  ("ac", "d", "★★★空调状态★★★", 15)]
    results = []
    for category, method, title, count in categories:
        match = re.search(r"^===== [^\n]* Li4/b;->" + method + r"\(\)Ljava/lang/String;[^\n]*\n(.*?)(?=^===== |\Z)", evidence, re.M | re.S)
        assert match, "Missing recovered builder: " + method
        block = match.group(1)
        decoded = re.findall(r'# g2\.a DECODED: ("(?:[^"\\]|\\.)*")', block)
        strings = [json.loads(item) for item in decoded]
        assert "mqttName" in strings and "DiFans=" in strings and title in strings, (category, "identity/title contract", strings)
        fields = strings[strings.index(title) + 1:]
        assert len(fields) == count and len(set(fields)) == count, (category, fields)
        production = re.search(r"case \." + category + r":\s*return \[([^\]]+)\]", models)
        assert production, "Missing production category: " + category
        production_fields = re.findall(r'"([^"]+)"', production.group(1))
        assert production_fields == fields, (category, "production mismatch", production_fields, fields)
        fixture = re.search(r'\(\.' + category + r', "([^"\n]+)\\n" \+ #"(.+?)"#\)', tests)
        assert fixture, "Missing complete fixture: " + category
        assert fixture.group(1) == title + "CAR-A", category + ": same-line identity"
        fixture_fields = list(json.loads(fixture.group(2)))
        assert fixture_fields == fields, (category, "fixture mismatch", fixture_fields, fields)
        results.append({"category": category, "fields": count, "title": title})
    frozen = {
        "ios/VehicleBridge/VerifiedDkProtocol.swift": "9719ca330640ae9238e294fa7f27de907c35288ea1c8ca951ab790e82835940b",
        "tools/VerifiedDkProtocolTest.swift": "6f5165e39271b250aa7f16c1ed0bb4d88078367f08da72718b729c7985288e6e",
        "tools/dk-port-crosscheck.py": "88f813f781baa8a46be1d21069270f022d54854e8dae44782074b337cbf79173",
    }
    for relative, expected in frozen.items():
        assert hashlib.sha256((ROOT / relative).read_bytes()).hexdigest() == expected, "Frozen DK source differs: " + relative
    print(json.dumps({"status": "PASS", "scope": "static original-builder / production-table / fixture comparison; no Swift runtime", "categories": results, "frozenDkHashes": len(frozen)}, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
