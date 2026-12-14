from pathlib import Path
import subprocess,json,hashlib,time,shlex,datetime,sys,os
root=Path(__file__).resolve().parent; repo=root.parents[1]
swift=os.environ.get('VEHICLE_BRIDGE_SWIFTC','/tmp/vehicle-bridge-swift-6.0.3/usr/bin/swiftc')
(root/'logs').mkdir(exist_ok=True)
(root/'bin').mkdir(exist_ok=True)
sources=sorted((repo/'ios').rglob('*.swift'))+[repo/'tools/DmSnapshotContractTest.swift']
manifest={'started_at':datetime.datetime.now(datetime.timezone.utc).isoformat(),'swiftc':swift,'source_sha256':{str(p.relative_to(repo)):hashlib.sha256(p.read_bytes()).hexdigest() for p in sources},'steps':[]}
def run(name,command,timeout=120):
    start=time.monotonic()
    try:
        r=subprocess.run(command,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=timeout,cwd=repo)
    except OSError as error:
        r=subprocess.CompletedProcess(command,127,f'{type(error).__name__}: {error}\n')
    except subprocess.TimeoutExpired as error:
        partial=error.stdout or ''
        if isinstance(partial,bytes): partial=partial.decode('utf-8',errors='replace')
        r=subprocess.CompletedProcess(command,124,partial+f'\nTimeout after {timeout}s\n')
    log=root/'logs'/(name+'.log'); log.write_text('$ '+shlex.join(command)+'\n\n'+r.stdout+f'\n[exit code: {r.returncode}]\n')
    manifest['steps'].append({'name':name,'command':command,'exit_code':r.returncode,'seconds':round(time.monotonic()-start,3),'log':str(log.relative_to(root))})
    print(name,r.returncode,r.stdout[-5000:],flush=True); return r.returncode==0
exe=str(root/'bin/dm-snapshot-contract')
if run('dm-snapshot-current-compile',[swift,'-swift-version','5','-parse-as-library',str(repo/'ios/VehicleBridge/Models.swift'),str(repo/'ios/VehicleBridge/DmSnapshot.swift'),str(repo/'tools/DmSnapshotContractTest.swift'),'-o',exe]): run('dm-snapshot-current-run',[exe])
run('all-ios-recursive-swift-syntax-current',[swift,'-frontend','-parse',*map(str,sources[:-1])])
manifest['syntax_source_count']=len(sources)-1
manifest['source_changed_during_run']=[str(p.relative_to(repo)) for p in sources if hashlib.sha256(p.read_bytes()).hexdigest()!=manifest['source_sha256'][str(p.relative_to(repo))]]
manifest['overall']='PASS' if len(manifest['steps'])==3 and all(x['exit_code']==0 for x in manifest['steps']) and not manifest['source_changed_during_run'] else 'FAIL'
manifest['completed_at']=datetime.datetime.now(datetime.timezone.utc).isoformat()
(root/'dm-snapshot-current-results.json').write_text(json.dumps(manifest,indent=2));print(json.dumps(manifest,indent=2))
sys.exit(0 if manifest['overall']=='PASS' else 1)
