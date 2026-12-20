#!/bin/bash
# Run from any directory on a Mac with Xcode selected via xcode-select.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${BUILD_OUTPUT_DIR:-$ROOT/ios/build-review/$(date -u +%Y%m%dT%H%M%SZ)-$$}"
if [ -e "$OUT" ]; then
  printf 'Use a new output directory: %s\n' "$OUT" >&2
  exit 2
fi
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
export ROOT OUT
STAGE=preflight
record_failure() {
  local result=$?
  trap - EXIT
  if [ "$result" -ne 0 ]; then
    BUILD_EXIT_CODE="$result" BUILD_STAGE="$STAGE" python3 - <<'PY'
import os, pathlib, json, datetime
out=pathlib.Path(os.environ['OUT'])
result={'completed_at':datetime.datetime.now(datetime.timezone.utc).isoformat(),'overall':'FAIL','failed_stage':os.environ['BUILD_STAGE'],'exit_code':int(os.environ['BUILD_EXIT_CODE']),'signed':False,'install_verified':False,'vehicle_verified':False}
(out/'build-failure.json').write_text(json.dumps(result,indent=2)+'\n')
PY
  fi
  exit "$result"
}
trap record_failure EXIT
# Hash inputs before tool preflight so failed attempts identify their source too.
python3 - <<'PY'
import os, pathlib, hashlib, json
root=pathlib.Path(os.environ['ROOT']); out=pathlib.Path(os.environ['OUT'])
paths=[root/'tools/DmSnapshotContractTest.swift',root/'tools/OfficialCloudControlContractTest.swift',root/'tools/BleRSSIWaveformContractTest.swift',root/'tools/MQTTCertificateContractTest.swift',root/'tools/build_ios_review.sh',root/'tools/verify_unsigned_ipa.py',root/'ios/tests/test_automation.c']
for base in [root/'ios/VehicleBridge',root/'ios/VehicleBridge.xcodeproj']:
    paths.extend(p for p in base.rglob('*') if p.is_file() and 'xcuserdata' not in p.parts)
files={str(p.relative_to(root)):hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(paths)}
(out/'source-manifest.json').write_text(json.dumps({'files':files},indent=2)+'\n')
PY
if ! command -v xcrun >/dev/null || ! command -v xcodebuild >/dev/null; then
  printf '%s\n' 'Select an installed Xcode before running this script.' >&2
  exit 2
fi
xcodebuild -version > "$OUT/xcode-version.txt"
STAGE=snapshot-contract
xcrun swiftc -swift-version 5 -O -parse-as-library \
  "$ROOT/ios/VehicleBridge/Models.swift" "$ROOT/ios/VehicleBridge/DmSnapshot.swift" \
  "$ROOT/tools/DmSnapshotContractTest.swift" -o "$OUT/dm-snapshot-test" \
  2>&1 | tee "$OUT/dm-snapshot-compile.log"
"$OUT/dm-snapshot-test" 2>&1 | tee "$OUT/dm-snapshot-test.log"
STAGE=headunit-command-contract
xcrun swiftc -swift-version 5 -O -parse-as-library \
  "$ROOT/ios/VehicleBridge/LocalTCPFrames.swift" "$ROOT/ios/VehicleBridge/LocalHeadUnitTextCommand.swift" \
  "$ROOT/tools/LocalHeadUnitCommandContractTest.swift" -o "$OUT/local-headunit-command-test" \
  2>&1 | tee "$OUT/local-headunit-command-compile.log"
"$OUT/local-headunit-command-test" 2>&1 | tee "$OUT/local-headunit-command-test.log"
STAGE=scene-sync-contract
xcrun swiftc -swift-version 5 -O -parse-as-library \
  "$ROOT/ios/VehicleBridge/BydAES.swift" "$ROOT/ios/VehicleBridge/DmSceneModel.swift" \
  "$ROOT/tools/SceneSyncContractTest.swift" -o "$OUT/scene-sync-test" \
  2>&1 | tee "$OUT/scene-sync-compile.log"
"$OUT/scene-sync-test" 2>&1 | tee "$OUT/scene-sync-test.log"
STAGE=ble-automation-contract
xcrun clang -std=c11 -O2 -Wall -Wextra -Werror -pedantic \
  -I "$ROOT/ios/VehicleBridge/Key/Core" \
  "$ROOT/ios/VehicleBridge/Key/Core/SKAutomation.c" \
  "$ROOT/ios/tests/test_automation.c" -lm -o "$OUT/ble-automation-test" \
  2>&1 | tee "$OUT/ble-automation-compile.log"
"$OUT/ble-automation-test" 2>&1 | tee "$OUT/ble-automation-test.log"
STAGE=ble-waveform-contract
xcrun swiftc -swift-version 5 -O -parse-as-library \
  "$ROOT/ios/VehicleBridge/BleRSSIWaveform.swift" \
  "$ROOT/tools/BleRSSIWaveformContractTest.swift" -o "$OUT/ble-waveform-test" \
  2>&1 | tee "$OUT/ble-waveform-compile.log"
"$OUT/ble-waveform-test" 2>&1 | tee "$OUT/ble-waveform-test.log"
STAGE=mqtt-certificate-contract
xcrun swiftc -swift-version 5 -O -parse-as-library \
  "$ROOT/ios/VehicleBridge/MQTLCertificate.swift" \
  "$ROOT/tools/MQTTCertificateContractTest.swift" -o "$OUT/mqtt-certificate-test" \
  2>&1 | tee "$OUT/mqtt-certificate-compile.log"
"$OUT/mqtt-certificate-test" 2>&1 | tee "$OUT/mqtt-certificate-test.log"
STAGE=cloud-contract
xcrun clang -std=c11 -O2 -Wall -Wextra -Werror -pedantic -c \
  "$ROOT/ios/VehicleBridge/WatchCloudCodec.c" -o "$OUT/WatchCloudCodec.o" \
  2>&1 | tee "$OUT/cloud-codec-compile.log"
xcrun swiftc -swift-version 5 -parse-as-library \
  -import-objc-header "$ROOT/ios/VehicleBridge/WatchCloudCodec.h" \
  "$ROOT/ios/VehicleBridge/OfficialCloudTypes.swift" \
  "$ROOT/ios/VehicleBridge/OfficialCloudCrypto.swift" \
  "$ROOT/ios/VehicleBridge/WatchCloudNative.swift" \
  "$ROOT/ios/VehicleBridge/WatchCloudOuterAdapter.swift" \
  "$ROOT/ios/VehicleBridge/OfficialCloudAuthorizer.swift" \
  "$ROOT/tools/OfficialCloudControlContractTest.swift" \
  "$OUT/WatchCloudCodec.o" -o "$OUT/cloud-control-test" \
  2>&1 | tee "$OUT/cloud-control-compile.log"
"$OUT/cloud-control-test" 2>&1 | tee "$OUT/cloud-control-test.log"
STAGE=simulator-build
xcodebuild -project "$ROOT/ios/VehicleBridge.xcodeproj" -scheme VehicleBridge \
  -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$OUT/simulator-derived" CODE_SIGNING_ALLOWED=NO build \
  2>&1 | tee "$OUT/simulator-build.log"
STAGE=device-archive
xcodebuild -project "$ROOT/ios/VehicleBridge.xcodeproj" -scheme VehicleBridge \
  -configuration Release -sdk iphoneos -archivePath "$OUT/VehicleBridge.xcarchive" \
  -derivedDataPath "$OUT/device-derived" CODE_SIGNING_ALLOWED=NO archive \
  2>&1 | tee "$OUT/device-archive.log"
STAGE=package-and-verify
mkdir -p "$OUT/Payload"
ditto "$OUT/VehicleBridge.xcarchive/Products/Applications/VehicleBridge.app" "$OUT/Payload/VehicleBridge.app"
(cd "$OUT" && /usr/bin/zip -qry VehicleBridge-unsigned.ipa Payload)
python3 "$ROOT/tools/verify_unsigned_ipa.py" "$OUT/VehicleBridge-unsigned.ipa" \
  "$OUT/Payload/VehicleBridge.app" "$ROOT/ios/VehicleBridge/Info.plist" \
  > "$OUT/ipa-verification.json" 2> >(tee "$OUT/ipa-verification.log" >&2)
python3 - <<'PY'
import os, pathlib, hashlib, json, datetime
root=pathlib.Path(os.environ['ROOT']); out=pathlib.Path(os.environ['OUT'])
manifest=json.loads((out/'source-manifest.json').read_text())
changed=[p for p,h in manifest['files'].items() if not (root/p).is_file() or hashlib.sha256((root/p).read_bytes()).hexdigest()!=h]
if changed:
    raise SystemExit('Source changed during build: '+', '.join(changed))
ipa=out/'VehicleBridge-unsigned.ipa'
verification=json.loads((out/'ipa-verification.json').read_text())
result={'completed_at':datetime.datetime.now(datetime.timezone.utc).isoformat(),'source_manifest':'source-manifest.json','source_changed_during_build':changed,'native_contracts':'PASS','simulator_build':'PASS','device_archive':'PASS','ipa':ipa.name,'ipa_sha256':hashlib.sha256(ipa.read_bytes()).hexdigest(),'signed':False,'install_verified':False,'vehicle_verified':False}
result.update(verification)
(out/'build-result.json').write_text(json.dumps(result,indent=2)+'\n')
print(json.dumps(result,indent=2))
PY
printf 'Build output: %s\n' "$OUT"
