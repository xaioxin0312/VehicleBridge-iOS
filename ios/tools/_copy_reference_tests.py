from pathlib import Path
R=Path(__file__).resolve().parents[1]
src=Path(r'D:\RJ\AI\AIII\vehicle-app-review-20261208\unpacked\source\SongKey16\tests')
tests=R/'tests';tests.mkdir(exist_ok=True)
for name in ('test_protocol.c','test_automation.c','test_coordinator_policy.c'):
    text=(src/name).read_text(encoding='utf-8')
    if name=='test_protocol.c': text=text.replace('../Sources/Core/SKProtocol.c','../VehicleBridge/Key/Core/SKProtocol.c')
    (tests/name).write_text(text,encoding='utf-8',newline='\n')
print('COPIED_REFERENCE_C_TESTS 3 (offline reference, not live Swift/BLE validation)')
