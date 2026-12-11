"""Build and verify WatchCloudCodec using an existing POSIX C compiler.

Run this script inside WSL/Linux/macOS. All outputs stay under tools/cloud-codec.
External programs inherit stdio, so this does not require subprocess pipe access.
"""
from __future__ import annotations
import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import platform
import shlex
import subprocess
import sys

HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[1]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def source_path(name):
    # Manifest preserves the original Windows provenance. For the same checkout
    # under WSL, translate drive-letter paths without changing the manifest.
    if sys.platform!='win32' and len(name)>2 and name[1:3] in (':\\',':/'):
        return Path('/mnt/'+name[0].lower()+'/'+name[3:].replace('\\','/'))
    return Path(name)


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--cc',default='cc')
    p.add_argument('--sanitize',action='store_true',help='also run ASan + UBSan standalone C checks')
    a=p.parse_args()
    report={'result':'RUNNING','utc':datetime.now(timezone.utc).isoformat(),
            'platform':platform.platform(),'commands':[],'source_hashes':{},'generated_hashes':{}}
    report_path=HERE/'verification-results.json'
    def save(): report_path.write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8',newline='\n')
    def run(command):
        print('+ '+shlex.join(map(str,command)),flush=True)
        completed=subprocess.run(list(map(str,command)),cwd=ROOT,check=False)
        report['commands'].append({'argv':list(map(str,command)),'exit_code':completed.returncode})
        save()
        if completed.returncode: raise RuntimeError('command failed: '+shlex.join(map(str,command)))
    try:
        manifest=json.loads((HERE/'generated-manifest.json').read_text(encoding='utf-8'))
        for name,wanted in manifest['sources'].items():
            actual=digest(source_path(name))
            report['source_hashes'][name]={'sha256':actual,'unchanged':actual==wanted}
            if actual!=wanted: raise AssertionError('frozen source changed: '+name)
        for name,wanted in manifest['generated'].items():
            actual=digest(ROOT/Path(name.replace('\\','/')))
            report['generated_hashes'][name]={'sha256':actual,'matches_manifest':actual==wanted}
            if actual!=wanted: raise AssertionError('generated include changed: '+name)
        c=ROOT/'ios/VehicleBridge/WatchCloudCodec.c';test=HERE/'test_contract.c'
        library=HERE/('libwatchcloud.dylib' if sys.platform=='darwin' else 'libwatchcloud.so')
        common=[a.cc,'-std=c99','-Wall','-Wextra','-Wpedantic','-Werror']
        run(common+['-O2','-dynamiclib' if sys.platform=='darwin' else '-shared','-fPIC','-o',library,c])
        run(common+['-O2','-o',HERE/'test_contract',test,c])
        run([HERE/'test_contract'])
        run([sys.executable,'-B',HERE/'test_codec.py','--library',library])
        if a.sanitize:
            run(common+['-O1','-g','-fsanitize=address,undefined','-fno-omit-frame-pointer',
                        '-o',HERE/'test_contract_sanitize',test,c])
            run([HERE/'test_contract_sanitize'])
        details=json.loads((HERE/'test-results.json').read_text(encoding='utf-8'))
        report.update(result='PASS',model_assertions=details['assertions'],
                      embedded_encode_matches=details['embedded_encode_matches'],
                      embedded_decode_matches=details['embedded_decode_matches'],
                      sanitizer_passed=a.sanitize,
                      c_source_sha256=digest(c),c_header_sha256=digest(c.with_suffix('.h')),
                      standalone_test_sha256=digest(test),
                      model_result_sha256=digest(HERE/'test-results.json'),
                      network_requests=0,native_android_or_ios_execution=False)
    except Exception as exc:
        report.update(result='FAIL',error=str(exc));save();raise
    save()
    print(json.dumps({'result':report['result'],'model_assertions':report['model_assertions'],
                      'frozen_source_hashes_unchanged':len(report['source_hashes']),
                      'generated_hashes_match':len(report['generated_hashes']),
                      'sanitizer_passed':report['sanitizer_passed'],'report':str(report_path)},indent=2))


if __name__=='__main__': main()
