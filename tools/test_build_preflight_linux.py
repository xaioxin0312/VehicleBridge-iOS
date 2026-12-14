"""Exercise real build-script failure paths with isolated tools, never Xcode."""
import json
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


script = Path(__file__).resolve().parents[1] / 'tools/build_ios_review.sh'
bash = shutil.which('bash')
assert bash, 'bash is required'


def executable(path, text):
    path.write_text(text, encoding='utf-8')
    path.chmod(0o755)


def run_case(root, name, code, stage, mode=None, log=None, diagnostic=None):
    case = root / name
    tools = case / 'bin'
    tools.mkdir(parents=True)
    # Keep preflight deterministic even on hosts that have Apple tools installed.
    for command in ('dirname', 'mkdir', 'tee'):
        location = shutil.which(command)
        assert location, f'{command} is required'
        (tools / command).symlink_to(location)
    (tools / 'python3').symlink_to(sys.executable)
    if mode:
        executable(tools / 'xcodebuild', '''#!/bin/bash
if [ "$#" -eq 1 ] && [ "$1" = -version ]; then
  printf 'Xcode failure-test stub\\n'
else
  printf 'Unexpected Xcode build invocation\\n' >&2
  exit 99
fi
''')
        executable(tools / 'xcrun', f'''#!{sys.executable}
import pathlib, sys
if sys.argv[1] != 'swiftc':
    raise SystemExit('Unexpected tool invocation: ' + repr(sys.argv))
if {mode!r} == 'compile':
    print('compile failure diagnostic', file=sys.stderr)
    raise SystemExit(37)
out = pathlib.Path(sys.argv[sys.argv.index('-o') + 1])
out.write_text('#!/bin/bash\\nprintf "runtime failure diagnostic\\\\n" >&2\\nexit 42\\n')
out.chmod(0o755)
''')
    output = case / 'review'
    result = subprocess.run(
        [bash, str(script)],
        env=dict(os.environ, PATH=str(tools), BUILD_OUTPUT_DIR=str(output)),
        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=30,
    )
    evidence = json.loads((output / 'build-failure.json').read_text())
    manifest = json.loads((output / 'source-manifest.json').read_text())
    assert manifest['files']['tools/build_ios_review.sh'] == hashlib.sha256(script.read_bytes()).hexdigest(), name
    assert 'ios/VehicleBridge/Info.plist' in manifest['files'], name
    assert result.returncode == code, (name, result.returncode, result.stdout)
    assert evidence['failed_stage'] == stage, (name, evidence)
    assert evidence['exit_code'] == code and evidence['overall'] == 'FAIL', (name, evidence)
    assert not (output / 'build-result.json').exists(), name
    if log:
        assert diagnostic in (output / log).read_text(), (name, result.stdout)
    print(f'PASS {name}: exit={code}, stage={stage}, no success JSON'
          + (f', diagnostic in {log}' if log else ''))


with tempfile.TemporaryDirectory(prefix='vb-build-preflight-') as directory:
    root = Path(directory)
    run_case(root, 'missing-Xcode', 2, 'preflight')
    run_case(root, 'compile-failure', 37, 'snapshot-contract', mode='compile',
             log='dm-snapshot-compile.log', diagnostic='compile failure diagnostic')
    run_case(root, 'runtime-stderr-failure', 42, 'snapshot-contract', mode='runtime',
             log='dm-snapshot-test.log', diagnostic='runtime failure diagnostic')
