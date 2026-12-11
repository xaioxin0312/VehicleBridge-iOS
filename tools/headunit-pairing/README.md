# Android head-unit pairing checks

This suite compiles and executes the production classes in `app/src/main/java/com/vehiclebridge/collector`; it does not reimplement their MQTT, pairing, command or snapshot logic. Test sockets and synthetic samples are fixtures. No OEM/cloud calls are issued by these checks.

## Run

From the workspace root on Windows:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools/headunit-pairing/run.ps1 -CompileAndroid
```

`-CompileAndroid` adds a narrow javac pass for the production service/UI/helpers and existing OEM adapter against the installed Android 36 API jar. The parent integration task owns full Gradle assemble/lint. The script accepts `-JdkRoot`, `-JsonJar` and `-ZxingJar` to override installed dependencies. Its defaults use the existing sibling `lx-car` JDK/SDK and existing `phone-diagnostics` JSON fixture jar; it does not install or upgrade them.

## Verified result

The final run on 2026-12-11 completed with exit code 0:

```text
collector loopback: PASS (155 assertions; production MQTT real sockets; bidirectional QoS0/1, fragments, SUBACK, reordered/wrong ACKs, retained, reader guard, cancellation, timeouts, idle heartbeat)
headunit pairing: PASS (136 assertions; production pairing/QR exact 2900-byte decode, strict command/time/identity, durable UUID dedupe/cancel, demo snapshot, real MQTT + worker + business sequence)
Android collector/UI narrow javac: PASS (android-36.jar; production OEM source read only)
```

The Android compile emits the expected deprecated API note for the foreground Service/Notification APIs; no compile error. The pure-Java production and fixture compilation uses Java 8 target with `-Xlint:all -Werror`.

## Coverage

- Production MQTT 3.1.1: real CONNECT, SUBSCRIBE/SUBACK, outbound QoS1 retain=false, inbound QoS0/1, exact PUBACK, Unicode and multibyte remaining length, fragmentation, concurrent and reordered ACKs, wrong/cross-kind/malformed ACKs, retained/DUP flags, cancellation during CONNECT/SUBSCRIBE/PUBLISH, bounded ACK and heartbeat timeout, and callback self-wait guard.
- Real CONNECT credential fields: username/password are not trimmed; binary password preserves NUL and Unicode noncharacters; MQTT UTF-8 fields reject NUL, malformed surrogate input and Unicode noncharacters.
- Pairing parser/serializer: schema, stable identity, all three distinct topic directions, endpoint rules, optional mqtts phone fallback, strict field types, omitted credentials default empty, exact credential roundtrip, strict JSON duplicate/trailing/number handling, hidden credentials and WSS query in ordinary summary.
- Production QR: ZXing encodes the exact exported JSON; decoding the production matrix returns the byte-identical UTF-8 content for both a Unicode example and the exact 2900-byte boundary. 2901 bytes produces an explicit error without truncation. QR uses UTF-8, L error correction and a four-module quiet zone. L is required because version 40 M holds only 2331 binary bytes, while L holds 2953.
- Production command dispatcher: exact actual command topic/vehicle/schema, QoS1, retained filtering, strict UUID/time/payload validation, read-only snapshot, unknown action unsupported, expiry/future clock skew, exact legacy status query only, received then terminal receipt, durable bounded 128 UUID/final-result cache, same UUID with changed intent ignored, original UUID spelling echoed with case-insensitive durable dedupe, interrupted generation never replayed after restart.
- Production envelope: real sampling callback is called exactly once for a fresh snapshot; demo source, empty metrics and OEM-missing diagnostics stay intact. succeeded contains only the state sequence whose outgoing publication received PUBACK.
- Combined production MQTT + command worker + envelope: retained and wrong-vehicle messages are ignored; duplicate arrives while worker awaits a state PUBACK; the reader ACKs/enqueues without deadlock; only one sample executes and both terminal receipts reference the same confirmed sequence.

## Dependency provenance

Production Gradle dependency: `com.google.zxing:core:3.5.3` (the only added app dependency).

The standalone test jar is downloaded from the official Maven Central artifact:

https://repo.maven.apache.org/maven2/com/google/zxing/core/3.5.3/core-3.5.3.jar

SHA-256 of `deps/core-3.5.3.jar`:

```text
8D8064C1636FDAEF7189DD9055C7D59950A8940A12F2293956446EC3C109FD82
```

## Physical verification still separate

- Install/run the head-unit APK; generate/scan/copy the pairing JSON on Android and iPhone, including a long QR and Unicode configuration.
- Verify mqtts certificate/hostname trust and any explicit WSS phone route against the same Broker namespace.
- Verify actual Service start/stop/restart, process death, network loss/reconnect, queue saturation and wall-clock differences on the device. The host suite validates production cancellation/dedupe machinery and compilation, not Android runtime scheduling.
- Send a fresh snapshot from the phone and observe separately: phone publish, Broker PUBACK, head-unit received/final reply, and matching state sequence on the phone.
- Verify OEM service availability, permissions, source/diagnostics and actual vehicle metrics on the head unit. Successful synthetic/demo snapshot transport is not evidence of real vehicle acquisition.

No application version, OEM adapter, DashboardActivity, iOS, root contract/document or original APK evidence is changed by this delegated Android implementation. This workspace has no `.git` metadata; final review used direct source inspection and the production compilation/socket regressions instead of a git diff.
