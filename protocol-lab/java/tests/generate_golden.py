#!/usr/bin/env python3
"""Independent offline fixture generator; never reads keys, devices, or networks.

Only fixed, public synthetic values below are used. Runtime Java has no Python
or external dependency; cryptography is an optional fixture-reproduction tool.
"""
from __future__ import annotations

import argparse
import hashlib
from pathlib import Path

import cryptography
from cryptography.hazmat.primitives import cmac
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

VECTORS = (
    (
        "dex_selftest_inputs",
        "0123456789ABCDEF0123456789ABCDEF",
        "0001020304050607",
        "1011121314151617",
    ),
    (
        "all_zero",
        "00000000000000000000000000000000",
        "0000000000000000",
        "0000000000000000",
    ),
    (
        "high_bits",
        "FFEEDDCCBBAA99887766554433221100",
        "80FF7F00A55AC33C",
        "F0E1D2C3B4A59687",
    ),
    (
        "asymmetric",
        "000102030405060708090A0B0C0D0E0F",
        "0123456789ABCDEF",
        "FEDCBA9876543210",
    ),
)


def frame_for(dk_hex: str, car_hex: str, app_hex: str) -> bytes:
    dk = bytes.fromhex(dk_hex)
    car = bytes.fromhex(car_hex)
    app = bytes.fromhex(app_hex)
    assert len(dk) == 16 and len(car) == len(app) == 8
    digest = hashlib.sha256(dk + car + app).digest()
    ek, ck = digest[:16], digest[16:]
    data = b"\xD8" + b"\xFF" * 11
    signer = cmac.CMAC(algorithms.AES(ck))
    signer.update(data)
    message = data + signer.finalize()[:4]
    mixed = bytes(a ^ b for a, b in zip(message, car + app, strict=True))
    encryptor = Cipher(algorithms.AES(ek), modes.ECB()).encryptor()
    encrypted = encryptor.update(mixed) + encryptor.finalize()
    return b"\x5B\xB5" + encrypted + b"\xF5\xFA"


def expected_file() -> bytes:
    lines = [
        "# Public synthetic fixtures, generated independently by Python cryptography.",
        "# No original DEX golden ciphertext exists; only the first input set is from its selfTest.",
        "format=vehiclebridge-dk-auth-golden-v1",
        "cases=" + ",".join(item[0] for item in VECTORS),
    ]
    for name, dk, car, app in VECTORS:
        frame = frame_for(dk, car, app)
        lines.extend(
            [
                "",
                name + ".dk=" + dk,
                name + ".car=" + car,
                name + ".app=" + app,
                name + ".frame=" + frame.hex().upper(),
                name + ".frameSha256=" + hashlib.sha256(frame).hexdigest(),
            ]
        )
    return ("\n".join(lines) + "\n").encode("ascii")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Compare without rewriting fixtures")
    args = parser.parse_args()
    destination = Path(__file__).resolve().parent / "vectors" / "golden-frames.properties"
    expected = expected_file()
    if args.check:
        if destination.read_bytes() != expected:
            raise SystemExit("Independent synthetic fixtures differ")
        print("PASS: independent offline synthetic fixtures (4/4)")
    else:
        destination.write_bytes(expected)
        print("Generated independent offline synthetic fixtures (4)")
    print("Python cryptography=" + cryptography.__version__)
    print("Fixture SHA-256=" + hashlib.sha256(expected).hexdigest())
    for name, dk, car, app in VECTORS:
        frame = frame_for(dk, car, app)
        print(name + ": frame=" + frame.hex().upper() + " sha256=" + hashlib.sha256(frame).hexdigest())


if __name__ == "__main__":
    main()
