#!/usr/bin/env python3
"""Independent fixed synthetic DK-wire vectors; no device, credential import or network I/O."""
from __future__ import annotations
import argparse
import hashlib
from pathlib import Path
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.cmac import CMAC

ROOT = Path(__file__).resolve().parent
OUT = ROOT / "wire-vectors.properties"


def crc(data: bytes) -> int:
    value = 0
    for octet in data:
        value ^= octet
        for _ in range(8):
            value = ((value << 1) ^ (7 if value & 128 else 0)) & 255
    return value


def rx(payload: bytes, head: bytes = bytes.fromhex("A55A")) -> bytes:
    assert len(payload) <= 15
    body = head + payload.ljust(15, b"\xff")
    return body + bytes([crc(body)]) + bytes.fromhex("F5FA")


def generate() -> str:
    # Public, fixed, synthetic material shared only as a cross-language test fixture.
    dk = bytes.fromhex("0123456789ABCDEF0123456789ABCDEF")
    car = bytes.fromhex("0001020304050607")
    app = bytes.fromhex("1011121314151617")
    digest = hashlib.sha256(dk + car + app).digest()
    lines = ["# Synthetic fixtures from Python cryptography; not captured vehicle traffic.",
             "format=vehiclebridge-dk-wire-v1", f"dk={dk.hex().upper()}",
             f"car={car.hex().upper()}", f"app={app.hex().upper()}",
             "wake=5AA5D50000F5FA"]
    for keyno in (0, 1, 255):
        body = bytes.fromhex("5AA5D6") + app + bytes([keyno]) + b"\xff" * 5
        frame = body + bytes([crc(body)]) + bytes.fromhex("F5FA")
        lines += [f"app{keyno}={frame.hex().upper()}",
                  f"app{keyno}.crc17={crc(body)}", f"app{keyno}.crc16={crc(body[:16])}"]
    cases = [("unlock0", 5, 0, b"\xff"*8), ("lock1", 7, 1, b"\xff"*8),
             ("unlock65535", 5, 65535, b"\xff"*8),
             ("lockextra", 7, 0x1234, bytes(range(8)))]
    for name, code, counter, extra in cases:
        data = bytes([0xE5, code]) + counter.to_bytes(2, "big") + extra
        cmac = CMAC(algorithms.AES(digest[16:]))
        cmac.update(data)
        tag4 = cmac.finalize()[:4]
        mixed = bytes(a ^ b for a, b in zip(data + tag4, car + app))
        enc = Cipher(algorithms.AES(digest[:16]), modes.ECB()).encryptor()
        frame = bytes.fromhex("5BB5") + enc.update(mixed) + enc.finalize() + bytes.fromhex("F5FA")
        lines += [f"{name}.data={data.hex().upper()}", f"{name}.frame={frame.hex().upper()}"]
    lines += [f"random={rx(bytes.fromhex('2AD601') + car + b'\x01').hex().upper()}"]
    for value in (1, 96, 97, 255):
        lines += [f"auth{value}={rx(bytes([0x2B, 0xD8, value]), bytes.fromhex('B55B')).hex().upper()}"]
    for name, data in [("lockack", bytes.fromhex("24E50701")),
                       ("unlockack", bytes.fromhex("24E50501")),
                       ("badack", bytes.fromhex("24E50702")),
                       ("wrongsecond", bytes.fromhex("24990701"))]:
        lines += [f"{name}={rx(data).hex().upper()}"]
    # dataInfo: type, two unvalidated header bytes, power, door/lock bitfields,
    # then seven unmodelled bytes and one reserved byte; rx appends the outer CRC.
    for name, fields in [("statuslocked", bytes.fromhex("FA55A5AA")),
                         ("statusunlocked", bytes.fromhex("FA555555")),
                         ("statusmixed", bytes.fromhex("FA39E976")),
                         ("statusunknown", bytes.fromhex("FAFFFFFF"))]:
        payload = bytes.fromhex("3D99C7") + fields + bytes.fromhex("1020304050607080")
        lines += [f"{name}={rx(payload).hex().upper()}"]
    return "\n".join(lines) + "\n"


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    output = generate()
    if args.check:
        assert OUT.read_text(encoding="utf-8") == output, "Synthetic fixture mismatch"
        print("Independent Python cryptography wire vectors: PASS")
    else:
        OUT.write_text(output, encoding="utf-8", newline="\n")
        print("Wrote fixed synthetic wire vectors")


if __name__ == "__main__":
    main()
