from pathlib import Path
import subprocess,json,hashlib,time,shlex
root=Path(__file__).resolve().parent; repo=root.parents[1]
swift='/tmp/vehicle-bridge-swift-6.0.3/usr/bin/swiftc'
steps=[]
for p in sorted((repo/'ios').rglob('*.swift')):
    command=[swift,'-frontend','-parse',str(p)]
    r=subprocess.run(command,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=30)
    steps.append({'source':str(p.relative_to(repo)),'sha256':hashlib.sha256(p.read_bytes()).hexdigest(),'exit_code':r.returncode,'output':r.stdout})
result={'source_count':len(steps),'passed':sum(x['exit_code']==0 for x in steps),'failed':[x['source'] for x in steps if x['exit_code']],'steps':steps}
(root/'logs/ios-individual-syntax.json').write_text(json.dumps(result,indent=2))
print(json.dumps(result,indent=2))
