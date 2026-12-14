"""Exercise verification process status in an isolated minimal tree."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parent / 'swift-portable-check/check_current.py'

class VerificationExitTests(unittest.TestCase):
    def run_case(self, mode):
        with tempfile.TemporaryDirectory(prefix='vehicle-display-exit-') as tmp:
            root = Path(tmp)
            tools = root / 'tools/swift-portable-check'
            tools.mkdir(parents=True)
            app = root / 'ios/VehicleBridge'
            app.mkdir(parents=True)
            (app / 'Models.swift').write_text('// isolated fixture\n')
            (app / 'DmSnapshot.swift').write_text('// isolated fixture\n')
            (root / 'tools/DmSnapshotContractTest.swift').write_text('// fixture\n')
            shutil.copy2(SCRIPT, tools / SCRIPT.name)
            compiler = root / 'compiler'
            compiler.write_text('''#!/usr/bin/env python3
import os, pathlib, sys
mode=os.environ['FIXTURE_MODE']
if mode=='compile-fail':
    print('fixture compiler error',file=sys.stderr)
    sys.exit(37)
if '-o' in sys.argv:
    out=pathlib.Path(sys.argv[sys.argv.index('-o')+1])
    out.write_text('#!/bin/sh\\nexit '+('42' if mode=='run-fail' else '0')+'\\n')
    out.chmod(0o755)
sys.exit(0)
''')
            compiler.chmod(0o755)
            env = dict(os.environ, FIXTURE_MODE=mode,
                       VEHICLE_BRIDGE_SWIFTC=str(root / 'missing') if mode=='missing' else str(compiler))
            result = subprocess.run(['python3', str(tools / SCRIPT.name)], env=env,
                                    text=True, capture_output=True, timeout=30)
            manifest = json.loads((tools / 'dm-snapshot-current-results.json').read_text())
            return result, manifest, '\n'.join(p.read_text() for p in (tools / 'logs').iterdir())

    def test_compile_failure(self):
        result, manifest, logs = self.run_case('compile-fail')
        self.assertEqual(result.returncode, 1)
        self.assertEqual(manifest['overall'], 'FAIL')
        self.assertEqual(manifest['steps'][0]['exit_code'], 37)
        self.assertNotIn('dm-snapshot-current-run', [s['name'] for s in manifest['steps']])
        self.assertIn('fixture compiler error', logs)

    def test_runtime_failure(self):
        result, manifest, _ = self.run_case('run-fail')
        self.assertEqual(result.returncode, 1)
        self.assertEqual(manifest['overall'], 'FAIL')
        self.assertEqual(manifest['steps'][1]['exit_code'], 42)

    def test_missing_compiler(self):
        result, manifest, _ = self.run_case('missing')
        self.assertEqual(result.returncode, 1)
        self.assertEqual(manifest['overall'], 'FAIL')
        self.assertEqual(manifest['steps'][0]['exit_code'], 127)

    def test_success(self):
        result, manifest, _ = self.run_case('pass')
        self.assertEqual(result.returncode, 0)
        self.assertEqual(manifest['overall'], 'PASS')
        self.assertEqual(len(manifest['steps']), 3)

if __name__ == '__main__':
    unittest.main()
