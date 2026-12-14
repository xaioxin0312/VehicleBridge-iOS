"""Package current iOS inputs without credentials, build products or toolchain downloads."""
from pathlib import Path
import datetime
import hashlib
import json
import zipfile

repo = Path(__file__).resolve().parents[1]
stamp = datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ')
output = repo / 'dist' / f'VehicleBridge-ios-source-review-{stamp}.zip'
paths = []
for base in [repo / 'ios/VehicleBridge', repo / 'ios/VehicleBridge.xcodeproj']:
    paths.extend(p for p in base.rglob('*') if p.is_file() and 'xcuserdata' not in p.parts)
paths.extend(repo / p for p in [
    'ios/README.md', '.github/workflows/build-check.yml',
    'tools/build_ios_review.sh', 'tools/package_ios_review.py',
    'tools/test_build_preflight_linux.py', 'tools/test_display_check_exit_linux.py',
    'tools/verify_unsigned_ipa.py', 'tools/test_verify_unsigned_ipa.py',
    'tools/DmSnapshotContractTest.swift', 'tools/OfficialCloudControlContractTest.swift',
    'tools/official-cloud-control-contract-results.json',
    'tools/swift-portable-check/dm-snapshot-current-results.json',
    'tools/swift-portable-check/check_current.py',
    'tools/run_official_cloud_control_contract.py',
])
contents = {p.relative_to(repo).as_posix(): p.read_bytes() for p in sorted(set(paths))}
manifest = {
    'created_at': datetime.datetime.now(datetime.timezone.utc).isoformat(),
    'kind': 'source-review-only',
    'apple_build_performed': False,
    'signed_ipa_included': False,
    'files': {name: hashlib.sha256(data).hexdigest() for name, data in contents.items()},
}
# Prevent packaging a display validation result for different source bytes.
display = json.loads(contents['tools/swift-portable-check/dm-snapshot-current-results.json'])
assert display['overall'] == 'PASS', 'Display verification did not pass'
assert not display['source_changed_during_run']
for name, digest in display['source_sha256'].items():
    name = name.replace('\\', '/')
    assert name in contents, f'Missing validated source: {name}'
    assert hashlib.sha256(contents[name]).hexdigest() == digest, f'Stale verification: {name}'
cloud = json.loads(contents['tools/official-cloud-control-contract-results.json'])
assert cloud['overall'] == 'PASS', 'Cloud verification did not pass'
assert not cloud['changed_during_run']
for name, digest in cloud['source_sha256'].items():
    name = name.replace('\\', '/')
    assert hashlib.sha256(contents[name]).hexdigest() == digest, f'Stale cloud verification: {name}'
output.parent.mkdir(exist_ok=True)
with zipfile.ZipFile(output, 'x', zipfile.ZIP_DEFLATED) as archive:
    for name, data in contents.items():
        archive.writestr(name, data)
    archive.writestr('SOURCE-MANIFEST.json', json.dumps(manifest, indent=2) + '\n')
with zipfile.ZipFile(output) as archive:
    assert archive.testzip() is None
    for name, digest in manifest['files'].items():
        assert hashlib.sha256(archive.read(name)).hexdigest() == digest
sha = hashlib.sha256(output.read_bytes()).hexdigest()
output.with_suffix('.sha256').write_text(f'{sha}  {output.name}\n')
print(json.dumps({'path': str(output), 'sha256': sha, 'files': len(contents), 'bytes': output.stat().st_size}, indent=2))
