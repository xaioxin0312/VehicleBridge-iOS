"""Focused source audit, not a substitute for Swift/Xcode compilation."""
import argparse
from pathlib import Path
import difflib
import hashlib
import re
import zipfile

ROOT = Path(__file__).resolve().parents[1]
BASELINE = ROOT / "dist/phone-diagnostics-0.1.0/VehicleBridge-source-phone-0.1.0.zip"
OWNED = {
    "ios/VehicleBridge/Models.swift": "8445ef39d7e22b1870c4468fa90081d8b9eacf4ea5876e6457b25bcfa7054f37",
    "ios/VehicleBridge/MQTTClient.swift": "bf2472d55944bf436b5b82243b51a5fb7a33bc51a2d1482615de8cc4465766a5",
    "ios/VehicleBridge/ContentView.swift": "b44963c76c6f146721caa7adc3b23897305080c4f8f9345bd0af1e29e3b2b8e6",
    "app/src/main/java/com/vehiclebridge/collector/SimpleMqttClient.java": "fa91b4f14dd956c107a094b926e215e6d01a8ef0238b44557250e3e413f679f2",
    "app/src/main/java/com/vehiclebridge/collector/CollectorService.java": "fd5536cf4f41dca343d9074142a5c837049280f38b5ca6536fe9a124778806f8",
    "app/src/main/java/com/vehiclebridge/collector/MainActivity.java": "260796729a6984cb37a8fbe10c2d170d4bb70ceb5ccade5fcebac41bda89907f",
}
PROTECTED = {
    "ios/VehicleBridge/BLEDiagnosticsManager.swift": "71edf9a056d644a3ac6be442081d5464e3c9767685f0ce513cbf7f9f9f69ac95",
    "ios/VehicleBridge/BLEDiagnosticsView.swift": "c25750a04a32021de79b36122eac39bf42b0dc9b3e48cac8d260226ccdbc5008",
    "phone-diagnostics/src/main/java/com/vehiclebridge/diagnostics/MainActivity.java": "cd52a781b3c6f68d568b7b3418ceea63d9c3e18b31086f524212ea5b70795e2d",
}


def sha(data):
    return hashlib.sha256(data).hexdigest()


def ble_shell(text):
    start = text.index("@MainActor\nstruct ContentView: View {")
    end = text.index("\n@MainActor\nprivate struct MQTTView", start)
    return text[start:end]


def require(source, *snippets):
    for snippet in snippets:
        assert snippet in source, f"missing source guard: {snippet}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--allow-concurrent-ble", action="store_true", help="Report BLE baseline differences without treating another agent's changes as MQTT edits")
    args = parser.parse_args()
    diff = []
    ble_changes = []
    sources = {}
    with zipfile.ZipFile(BASELINE) as archive:
        for relative, expected in OWNED.items():
            original_bytes = archive.read("VehicleBridge/" + relative)
            assert sha(original_bytes) == expected, f"wrong review baseline: {relative}"
            original = original_bytes.decode("utf-8").replace("\r\n", "\n")
            current = (ROOT / relative).read_text(encoding="utf-8")
            sources[Path(relative).name] = current
            diff.extend(difflib.unified_diff(original.splitlines(True), current.splitlines(True),
                                             fromfile="phone-0.1.0/" + relative, tofile="working/" + relative))
            if relative.endswith("ContentView.swift"):
                assert ble_shell(original) == ble_shell(current), "ContentView BLE tab/lifecycle shell changed"
        for relative, expected in PROTECTED.items():
            actual = sha((ROOT / relative).read_bytes())
            assert sha(archive.read("VehicleBridge/" + relative)) == expected, f"BLE archive baseline changed: {relative}"
            if actual != expected:
                ble_changes.append((relative, actual))
        if ble_changes and not args.allow_concurrent_ble:
            raise AssertionError(f"BLE baseline differs: {ble_changes}; inspect ownership, or pass --allow-concurrent-ble to report known concurrent edits")

    models = sources["Models.swift"]
    require(models, "case integer(Int64)", "public let sequence: Int64",
            'if let declaredSchema = object["schema"]', 'guard case .integer(let stamp)? = object["timestamp"]',
            'guard case .integer(let sequence)? = object["sequence"], sequence >= 0',
            'guard case .object(let raw)? = object["raw"]',
            'guard case .array(var diagnostics)? = object["diagnostics"]', "raw: object",
            "legacy timestamp fallback", "legacy source default: byd")
    mapping = re.search(r"private static let mappings: \[String: String\] = \[(.*?)\]", models).group(1)
    actual_mapping = dict(re.findall(r'"([^"]+)":"([^"]+)"', mapping))
    assert actual_mapping == {"speed": "speedKph", "bP": "socPct", "bR": "batteryRangeKm", "fP": "fuelPct", "fR": "fuelRangeKm", "tM": "totalMileageKm", "hevM": "hevMileageKm", "carType": "carType", "bE": "batteryEnergy", "fE": "fuelEnergy"}
    wire = sources["MQTTClient.swift"]
    require(wire, 'armDeadline(scheme == "wss"', 'armDeadline("等待 MQTT CONNACK")',
            'armDeadline("等待订阅 SUBACK")', 'armDeadline("等待心跳 PINGRESP")',
            "self.deadlineToken == token", "self.webSocket === ws", "self.tcp === connection",
            "NWParameters(tls: NWProtocolTLS.Options()", "URLSessionWebSocketTask",
            'negotiatedProtocol == "mqtt"', "index == 2 || digit != 0",
            "send(MQTTWire.puback(packetId: id))")
    assert "sec_protocol_options_set_verify_block" not in wire, "custom TLS verification introduced"
    assert "URLCredential(trust:" not in wire, "custom trust acceptance introduced"
    ui = sources["ContentView.swift"]
    require(ui, "mqtt.$status.sink", "mqtt.$phase.sink", "fallbackVehicleId: self.activeVehicleId",
            "self.rejectedCount += 1", "self.receivedTopic = actualTopic", "TimelineView(.periodic",
            'displayURL.query = nil; displayURL.fragment = nil', 'DisclosureGroup("raw',
            "本地演示快照；未接收网络消息", "超过 30 秒提示阈值")
    service = sources["CollectorService.java"]
    publish = service.index("client.publish(topic, payload);")
    saved = service.index('.putString("lastPublishedEnvelope", payload)')
    assert publish < saved
    require(service[publish:saved], "synchronized (loopLock)", "if (runId != generation) return;")
    require(service, 'putString("activeBroker", displayBroker(broker))', 'putString("lastPublishedTopic", topic)',
            'putString("lastError", "")', 'putLong("lastErrorAt", System.currentTimeMillis())',
            "Long.MAX_VALUE", "MQTT 连接/TLS/CONNACK", "下个采集周期重试")
    client = sources["SimpleMqttClient.java"]
    require(client, "connackError(connack[1] & 0xff)", 'throw new IOException("non-minimal MQTT response length")',
            "acknowledgedId != id", "TIMEOUT_MS = 12000", "HttpsURLConnection.getDefaultHostnameVerifier().verify")
    settings = sources["MainActivity.java"]
    require(settings, 'key.startsWith("active")', 'getLong("lastPublishedAt", 0L)', 'getLong("lastErrorAt", 0L)',
            "PUBACK 仅证明 Broker 接收")

    output = ROOT / "build/mqtt-checks"
    output.mkdir(parents=True, exist_ok=True)
    patch_path = output / "mqtt-remote-source.diff"
    patch_path.write_text("".join(diff), encoding="utf-8")
    print("MQTT source contracts: PASS (source inspection only, not Swift runtime/typecheck)")
    print("ContentView BLE tab/lifecycle block: PASS (exact baseline text)")
    if ble_changes:
        print("BLE source hashes: BASELINE DIFFERENCES (reported separately, not a preservation PASS)")
        for relative, actual in ble_changes:
            print(actual + "  " + relative)
    else:
        print("BLE source preservation: PASS (3 exact SHA256 matches)")
    print("Review diff: " + str(patch_path.relative_to(ROOT)))
    for relative in OWNED:
        print(sha((ROOT / relative).read_bytes()) + "  " + relative)


if __name__ == "__main__":
    main()
