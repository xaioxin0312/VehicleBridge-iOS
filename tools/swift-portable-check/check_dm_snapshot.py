#!/usr/bin/env python3
"""Verify, extract and exercise production Swift without editing production sources."""
from pathlib import Path
import subprocess, hashlib, json, time, datetime, sys
ROOT=Path(__file__).resolve().parent
REPO=ROOT.parents[1]
LOGS=ROOT/'logs'; LOGS.mkdir(exist_ok=True)
ARCHIVE=ROOT/'downloads/swift-6.0.3-RELEASE-ubuntu24.04.tar.gz.complete'
TOOLCHAIN=Path('/tmp/vehicle-bridge-swift-6.0.3')
SWIFTC=TOOLCHAIN/'usr/bin/swiftc'
SOURCE=REPO/'ios/VehicleBridge'
BIN=ROOT/'bin'; BIN.mkdir(exist_ok=True)
sources=sorted((REPO/'ios').rglob('*.swift'))
hashes={str(p.relative_to(REPO)):hashlib.sha256(p.read_bytes()).hexdigest() for p in sources}
test=REPO/'tools/DmSnapshotContractTest.swift'
hashes[str(test.relative_to(REPO))]=hashlib.sha256(test.read_bytes()).hexdigest()
manifest={'started_at':datetime.datetime.now(datetime.timezone.utc).isoformat(),'steps':[],'source_sha256':hashes,'scope':'Unmodified production Models.swift + DmSnapshot.swift contract runtime; recursive ios Swift syntax parse with Linux frontend; no iOS SDK typecheck/build'}
def save(): (ROOT/'dm-snapshot-results.json').write_text(json.dumps(manifest,indent=2))
def run(name,command,timeout=180):
    print('START',name,flush=True); start=time.monotonic()
    try:
        r=subprocess.run(command,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=timeout,cwd=REPO)
        code,output=r.returncode,r.stdout
    except subprocess.TimeoutExpired as e:
        code,output=124,str(e.stdout or '')+'\nTimeoutExpired'
    logfile=LOGS/(name+'.log')
    logfile.write_text('$ '+__import__('shlex').join(map(str,command))+'\n\n'+output+f'\n[exit code: {code}]\n')
    manifest['steps'].append({'name':name,'command':list(map(str,command)),'exit_code':code,'seconds':round(time.monotonic()-start,3),'log':str(logfile.relative_to(ROOT))})
    save(); print(output[-14000:],flush=True); print('EXIT',name,code,flush=True)
    return code==0
try:
    assert ARCHIVE.stat().st_size==783919592, 'Incomplete archive'
    manifest['archive_bytes']=ARCHIVE.stat().st_size
    manifest['archive_sha256']=hashlib.sha256(ARCHIVE.read_bytes()).hexdigest()
    keyring=Path('/tmp/vehicle-bridge-swift-gpg'); keyring.mkdir(mode=0o700,exist_ok=True)
    if not run('swift-signing-key-import',['gpg','--homedir',str(keyring),'--batch','--import',str(ROOT/'downloads/swift-all-keys.asc')]): raise RuntimeError('Signing key import failed')
    if not run('swift-archive-signature',['gpg','--homedir',str(keyring),'--batch','--verify',str(ROOT/'downloads/swift-6.0.3-RELEASE-ubuntu24.04.tar.gz.sig'),str(ARCHIVE)]): raise RuntimeError('Signature verification failed')
    TOOLCHAIN.mkdir(exist_ok=True)
    if not run('swift-toolchain-extract',['tar','-xzf',str(ARCHIVE),'-C',str(TOOLCHAIN),'--strip-components=1'],timeout=360): raise RuntimeError('Extraction failed')
    if not run('dm-swift-version',[str(SWIFTC),'--version']): raise RuntimeError('Swift unavailable')
    exe=BIN/'dm-snapshot-contract'
    compiled=run('dm-snapshot-contract-compile',[str(SWIFTC),'-swift-version','5','-parse-as-library',str(SOURCE/'Models.swift'),str(SOURCE/'DmSnapshot.swift'),str(test),'-o',str(exe)])
    if compiled: run('dm-snapshot-contract-run',[str(exe)])
    manifest['syntax_source_count']=len(sources)
    run('all-ios-recursive-swift-syntax',[str(SWIFTC),'-frontend','-parse',*map(str,sources)],timeout=180)
finally:
    manifest['source_changed_during_run']=[p for p,h in hashes.items() if hashlib.sha256((REPO/p).read_bytes()).hexdigest()!=h]
    manifest['completed_at']=datetime.datetime.now(datetime.timezone.utc).isoformat()
    manifest['overall']='PASS' if len(manifest['steps'])>=7 and all(x['exit_code']==0 for x in manifest['steps']) and not manifest['source_changed_during_run'] else 'FAIL'
    save(); print(json.dumps(manifest,indent=2),flush=True)
