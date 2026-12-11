#!/usr/bin/env sh
# Compile the checked-in destination sources; tests use synthetic bytes only.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/vehiclebridge-ios-c.XXXXXX")
# Compiled artifacts remain in this unique temporary folder for inspection.
printf 'Portable test output: %s\n' "$OUT"
CC=${CC:-cc}
FLAGS='-std=c11 -O2 -Wall -Wextra -Werror -pedantic'
CORE="$ROOT/VehicleBridge/Key/Core"
case "$(uname -s)" in
  Darwin) CRYPTO='' ;;
  *) CRYPTO='-lcrypto' ;;
esac
$CC $FLAGS "$ROOT/tests/test_protocol.c" $CRYPTO -o "$OUT/protocol"
$CC $FLAGS -I"$CORE" "$ROOT/tests/test_automation.c" "$CORE/SKAutomation.c" -lm -o "$OUT/automation"
$CC $FLAGS -I"$CORE" "$ROOT/tests/test_coordinator_policy.c" "$CORE/SKAutomation.c" -lm -o "$OUT/coordinator"
$CC $FLAGS -I"$CORE" "$ROOT/tests/test_preview_policy.c" -lm -o "$OUT/preview"
"$OUT/protocol"
"$OUT/automation"
"$OUT/coordinator"
"$OUT/preview"
printf '%s\n' 'REFERENCE_C_AND_LIVE_PREVIEW_PASS (not Swift/CoreBluetooth/runtime validation)'
