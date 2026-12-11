#!/usr/bin/env python3
"""Recompute PUBLIC DK fixtures and audit the Swift API surface.

Run from any directory: python tools/dk-port-crosscheck.py
Requires Python cryptography. Does NOT compile or execute Swift and is NOT a
substitute for the production-source Swift fixture on macOS. Original Java
fixtures and every other source file are read-only inputs.
"""
from __future__ import annotations

import hashlib
import re
from pathlib import Path

import cryptography
from cryptography.hazmat.primitives import cmac
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

ROOT = Path(__file__).resolve().parents[1]
AUTH = ROOT / "protocol-lab/java/tests/vectors/golden-frames.properties"
WIRE = ROOT / "protocol-lab/dk-wire/tests/wire-vectors.properties"
CORE = ROOT / "ios/VehicleBridge/VerifiedDkProtocol.swift"
TEST = ROOT / "tools/VerifiedDkProtocolTest.swift"


class Checks:
    def __init__(self) -> None:
        self.count = 0

    def check(self, name: str, condition: bool) -> None:
        if not condition:
            raise AssertionError(name)
        self.count += 1

    def rejects(self, name: str, action) -> None:
        try:
            action()
        except ValueError:
            self.count += 1
            return
        raise AssertionError("Expected ValueError: " + name)


def properties(path: Path) -> dict[str, str]:
    result = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        if not raw or raw.startswith("#"):
            continue
        key, value = raw.split("=", 1)
        if key in result:
            raise ValueError("Duplicate fixture key")
        result[key] = value
    return result


def aes(key: bytes, block: bytes, decrypt: bool = False) -> bytes:
    if len(key) != 16 or len(block) != 16:
        raise ValueError("AES input length")
    cipher = Cipher(algorithms.AES(key), modes.ECB())
    operation = cipher.decryptor() if decrypt else cipher.encryptor()
    return operation.update(block) + operation.finalize()


def reference_cmac(key: bytes, message: bytes) -> bytes:
    value = cmac.CMAC(algorithms.AES(key))
    value.update(message)
    return value.finalize()


def composed_cmac(key: bytes, message: bytes) -> bytes:
    # RFC 4493 block composition independently checked against cryptography.
    def double(block: bytes) -> bytes:
        number = int.from_bytes(block, "big")
        return (((number << 1) & ((1 << 128) - 1)) ^
                (0x87 if number >> 127 else 0)).to_bytes(16, "big")

    k1 = double(aes(key, bytes(16)))
    k2 = double(k1)
    complete = bool(message) and len(message) % 16 == 0
    blocks = len(message) // 16 + (not complete)
    chain = bytes(16)
    for index in range(blocks - 1):
        chain = aes(key, bytes(a ^ b for a, b in
                              zip(chain, message[index * 16:index * 16 + 16])))
    last = message[(blocks - 1) * 16:]
    if not complete:
        last += b"\x80" + bytes(15 - len(last))
    subkey = k1 if complete else k2
    return aes(key, bytes(a ^ b ^ c for a, b, c in zip(last, subkey, chain)))


def dk_hex(text: str) -> bytes:
    if re.fullmatch(r"[0-9A-Fa-f]{32}", text, re.ASCII) is None:
        raise ValueError("DK ASCII hex length")
    return bytes.fromhex(text)


def seal(dk: bytes, car: bytes, app: bytes, data12: bytes) -> bytes:
    if (len(dk), len(car), len(app), len(data12)) != (16, 8, 8, 12):
        raise ValueError("DK/random/DATA12 length")
    derived = hashlib.sha256(dk + car + app).digest()
    message = data12 + composed_cmac(derived[16:], data12)[:4]
    mixed = bytes(a ^ b for a, b in zip(message, car + app))
    return b"\x5B\xB5" + aes(derived[:16], mixed) + b"\xF5\xFA"


def control(dk: bytes, car: bytes, app: bytes, command: int,
            counter: int, extra: bytes | None = None) -> bytes:
    if command not in (5, 7) or type(counter) is not int or not 0 <= counter <= 65535:
        raise ValueError("Command/counter")
    extra = b"\xFF" * 8 if extra is None else extra
    if len(extra) != 8:
        raise ValueError("Extra length")
    return seal(dk, car, app, bytes([0xE5, command]) + counter.to_bytes(2, "big") + extra)


def crc8(raw: bytes, offset: int, length: int) -> int:
    if offset < 0 or length < 0 or offset > len(raw) or length > len(raw) - offset:
        raise ValueError("CRC range")
    result = 0
    for byte in raw[offset:offset + length]:
        result ^= byte
        for _ in range(8):
            result = ((result << 1) ^ (7 if result & 0x80 else 0)) & 255
    return result


def app_frame(app: bytes, key: int) -> bytes:
    if len(app) != 8 or type(key) is not int or not 0 <= key <= 255:
        raise ValueError("App random/key number")
    raw = b"\x5A\xA5\xD6" + app + bytes([key]) + b"\xFF" * 5
    return raw + bytes([crc8(raw, 0, 17)]) + b"\xF5\xFA"


def notification(raw: bytes) -> bytes:
    if len(raw) != 20 or raw[:2] not in (b"\xA5\x5A", b"\xB5\x5B"):
        raise ValueError("Notification length/head")
    if raw[-2:] != b"\xF5\xFA" or raw[17] != crc8(raw, 0, 17):
        raise ValueError("Notification tail/CRC")
    return raw


def status(raw: bytes) -> tuple[list[int], tuple[bool, bool, bool, bool]]:
    notification(raw)
    if raw[2] != 0x3D:
        raise ValueError("Status prefix")
    fields = [(raw[index] >> shift) & 3 for index, shift in
              [(6, 0), (6, 2), (6, 4), (6, 6), (7, 0), (7, 2),
               (7, 4), (7, 6), (8, 0), (8, 2), (8, 4)]]
    closed = all(code == 1 for code in fields[:6])
    locked = all(code == 2 for code in fields[6:10])
    unlocked = all(code == 1 for code in fields[6:10])
    return fields, (closed, locked, unlocked, closed and locked)


def replace(raw: bytes, index: int, value: int) -> bytes:
    value_raw = bytearray(raw)
    value_raw[index] = value
    value_raw[17] = crc8(value_raw, 0, 17)
    return bytes(value_raw)


class Stream:
    def __init__(self) -> None:
        self.pending = bytearray()

    def feed(self, chunk: bytes) -> list[bytes]:
        if len(chunk) > 4096:
            raise ValueError("Oversize before mutation")
        out = []
        for byte in chunk:
            self.pending.append(byte)
            if len(self.pending) == 20:
                try:
                    valid = notification(bytes(self.pending))
                except ValueError:
                    del self.pending[0]
                else:
                    out.append(valid)
                    self.pending.clear()
        return out


def main() -> None:
    checks = Checks()
    auth, wire = properties(AUTH), properties(WIRE)
    value = lambda name: bytes.fromhex(wire[name])
    checks.check("auth format", auth["format"] == "vehiclebridge-dk-auth-golden-v1")
    checks.check("wire format", wire["format"] == "vehiclebridge-dk-wire-v1")
    checks.check("FIPS AES", aes(bytes(range(16)), bytes.fromhex("00112233445566778899AABBCCDDEEFF")) ==
                 bytes.fromhex("69C4E0D86A7B0430D8CDB78070B4C55A"))
    key = bytes.fromhex("2B7E151628AED2A6ABF7158809CF4F3C")
    message = bytes.fromhex("6BC1BEE22E409F96E93D7E117393172AAE2D8A571E03AC9C9EB76FAC45AF8E51"
                            "30C81C46A35CE411E5FBC1191A0A52EFF69F2445DF4F9B17AD2B417BE66C3710")
    for length, tag in [(0, "BB1D6929E95937287FA37D129B756746"),
                        (16, "070A16B46B4D4144F79BDD9DD04A287C"),
                        (40, "DFA66747DE9AE63030CA32611497C827"),
                        (64, "51F0BEBF7E3B9D92FC49741779363CFE")]:
        checks.check("RFC4493", composed_cmac(key, message[:length]) == bytes.fromhex(tag))
    for length in [0, 1, 12, 15, 16, 17, 31, 32, 33, 40, 64, 65]:
        data = bytes((index * 73 + 19) & 255 for index in range(length))
        checks.check("CMAC independent composition", composed_cmac(key, data) == reference_cmac(key, data))

    names = auth["cases"].split(",")
    checks.check("four auth cases", len(names) == 4)
    for name in names:
        dk = dk_hex(auth[name + ".dk"])
        car = bytes.fromhex(auth[name + ".car"])
        app = bytes.fromhex(auth[name + ".app"])
        actual = seal(dk, car, app, b"\xD8" + b"\xFF" * 11)
        checks.check("auth " + name, actual.hex().upper() == auth[name + ".frame"])
        checks.check("auth hash " + name, hashlib.sha256(actual).hexdigest() == auth[name + ".frameSha256"])

    dk, car, app = value("dk"), value("car"), value("app")
    for name, command, counter, extra in [("unlock0", 5, 0, None), ("lock1", 7, 1, None),
                                         ("unlock65535", 5, 65535, None),
                                         ("lockextra", 7, 0x1234, bytes(range(8)))]:
        frame = control(dk, car, app, command, counter, extra)
        checks.check("control " + name, frame == value(name + ".frame"))
        derived = hashlib.sha256(dk + car + app).digest()
        decoded = bytes(a ^ b for a, b in zip(aes(derived[:16], frame[2:18], True), car + app))
        checks.check("control roundtrip DATA12", decoded[:12] == value(name + ".data"))
        checks.check("control MAC prefix", decoded[12:] == reference_cmac(derived[16:], decoded[:12])[:4])
    checks.check("wake", value("wake") == b"\x5A\xA5\xD5\x00\x00\xF5\xFA")
    checks.check("CRC standard", crc8(b"123456789", 0, 9) == 0xF4)
    checks.check("CRC empty", crc8(b"", 0, 0) == 0)
    for key_number in (0, 1, 255):
        frame = app_frame(app, key_number)
        checks.check("app frame", frame == value("app" + str(key_number)))
        for length in (16, 17):
            checks.check("CRC length", crc8(frame, 0, length) == int(wire[f"app{key_number}.crc{length}"]))
        checks.check("CRC off-by-one", crc8(frame, 0, 16) != frame[17])
    for name in ["random", "auth1", "auth96", "auth97", "auth255", "lockack", "unlockack",
                 "badack", "wrongsecond", "statuslocked", "statusunlocked", "statusmixed", "statusunknown"]:
        checks.check("validated notification " + name, notification(value(name)) == value(name))
    random = value("random")
    checks.check("random fields", random[2:4] == b"\x2A\xD6" and random[4] == random[13] == 1 and random[5:13] == car)
    for code in (1, 96, 97, 255):
        checks.check("auth unsigned fields", value(f"auth{code}")[2:5] == b"\x2B\xD8" + bytes([code]))
    for index in range(20):
        broken = bytearray(random)
        broken[index] ^= 1
        checks.rejects("transport corruption", lambda: notification(bytes(broken)))
    for name, predicates in [("statuslocked", (True, True, False, True)),
                             ("statusunlocked", (True, False, True, False)),
                             ("statusmixed", (False, False, False, False)),
                             ("statusunknown", (False, False, False, False))]:
        checks.check("status predicates " + name, status(value(name))[1] == predicates)
    checks.check("asymmetric fields", status(value("statusmixed"))[0] == [1, 2, 3, 0, 1, 2, 2, 3, 2, 1, 3])
    for index, shift in [(6, 0), (6, 2), (6, 4), (6, 6), (7, 0), (7, 2)]:
        for code in range(4):
            base = value("statuslocked")
            changed = replace(base, index, (base[index] & ~(3 << shift)) | (code << shift))
            checks.check("closure exact codes", status(changed)[1] == (code == 1, True, False, code == 1))
    for index, shift in [(7, 4), (7, 6), (8, 0), (8, 2)]:
        for code in range(4):
            for name in ["statuslocked", "statusunlocked"]:
                base = value(name)
                changed = replace(base, index, (base[index] & ~(3 << shift)) | (code << shift))
                predicate = status(changed)[1]
                checks.check("lock exact codes", predicate[1 if name == "statuslocked" else 2] ==
                             (code == (2 if name == "statuslocked" else 1)))
    for index in [3, 4, 5, 9, 10, 11, 12, 13, 14, 15, 16]:
        raw = value("statuslocked")
        checks.check("unmodelled status fields", status(replace(raw, index, raw[index] ^ 255))[1][3])
    for code in range(4):
        raw = value("statuslocked")
        fields, flags = status(replace(raw, 8, (raw[8] & ~0x30) | code << 4))
        checks.check("tailgate lock preserved/excluded", fields[-1] == code and flags[3])

    for split in range(21):
        stream = Stream()
        frames = stream.feed(random[:split]) + stream.feed(random[split:])
        checks.check("all fragment splits", frames == [random] and not stream.pending)
    stream = Stream()
    ack = value("lockack")
    checks.check("noise/coalescing", stream.feed(b"B" * 7 + random + ack + b"B" * 20) == [random, ack]
                 and len(stream.pending) == 19)
    stream = Stream()
    broken = bytearray(random)
    broken[17] ^= 1
    checks.check("CRC resync", stream.feed(bytes(broken) + ack) == [ack])
    stream = Stream()
    checks.check("junk bounded", stream.feed(bytes(4096)) == [] and len(stream.pending) == 19)
    stream = Stream()
    stream.feed(random[:9])
    checks.rejects("oversize", lambda: stream.feed(bytes(4097)))
    checks.check("oversize preserves state", stream.pending == random[:9])
    checks.check("partial resumes", stream.feed(random[9:]) == [random])
    valid = "0123456789ABCDEF0123456789ABCDEF"
    for bad in ["", " ", valid[1:], valid + "0", valid * 2, " " + valid, valid + " ", "0x" + valid,
                "G" + valid[1:], valid[:-1] + "g", "０" + valid[1:], "٠" + valid[1:],
                valid[:15] + ":" + valid[16:], valid[:15] + "\n" + valid[16:]]:
        checks.rejects("strict key hex", lambda: dk_hex(bad))
    for bad in [-1, 65536, True]:
        checks.rejects("counter range", lambda: control(dk, car, app, 5, bad))
    for offset, length in [(-1, 1), (0, -1), (3, 0), (1, 2), (1, 2**63 - 1)]:
        checks.rejects("CRC range", lambda: crc8(bytes(2), offset, length))
    numerical_count = checks.count

    source = CORE.read_text(encoding="utf-8")
    fixture = TEST.read_text(encoding="utf-8")
    for marker in ["import Foundation", "import CommonCrypto", "CC_SHA256(", "CCCrypt(",
                   "CCOptions(kCCOptionECBMode)", "public final class Session", "public func clear()",
                   "public static func decodeDkHex", "public static func buildAuth",
                   "public static func buildControl", "counter: UInt16", "keyNumber: UInt8",
                   "public static func parseNotification", "public static func parseVehicleStatus",
                   "public final class NotificationStream", "maximumChunkSize = 4096"]:
        checks.check("Swift static API marker: " + marker, marker in source)
    checks.check("no default counter", re.search(r"counter:\s*UInt16\s*=", source) is None)
    checks.check("no old reference Core dependency", not any(token in source for token in
                 ["sk_auth_frame", "sk_control_frame", "SKProtocol.h", "CryptoKit"]))
    checks.check("private validated constructor", "fileprivate init(validatedRaw:" in source)
    checks.check("fixture compiles production file", "ios/VehicleBridge/VerifiedDkProtocol.swift" in fixture)
    checks.check("fixture reports assertions", "checks.count" in fixture and "@main" in fixture)
    for marker in ["DK.buildAuth", "DK.buildControl", "DK.Session", "DK.parseNotification",
                   "DK.parseVehicleRandom", "DK.parseAuthResult", "DK.parseControlReply",
                   "DK.parseVehicleStatus", "DK.NotificationStream", "DK.cmac", "DK.aes128"]:
        checks.check("fixture production invocation: " + marker, marker in fixture)
    print(f"PASS: {numerical_count} Python synthetic fixture/contract assertions")
    print(f"PASS: {checks.count - numerical_count} Swift source-surface checks (not compilation)")
    print(f"cryptography={cryptography.__version__}; auth=4, control=4, app-random=3")
    print("Swift was NOT compiled or executed. Run the source-calling macOS fixture for that result.")
    print("These fixtures are synthetic; no BLE, cloud, or vehicle compatibility claim.")


if __name__ == "__main__":
    main()
