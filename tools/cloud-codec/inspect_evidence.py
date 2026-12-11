"""Read-only inspection of frozen WatchChan inputs; writes no evidence files."""
from __future__ import annotations
import argparse
import collections
import json
import sys
from pathlib import Path

sys.dont_write_bytecode = True
p = argparse.ArgumentParser()
p.add_argument('--evidence', type=Path, required=True)
a = p.parse_args()
sys.path.insert(0, str(a.evidence.resolve()))
import arm64_model as m
keys = json.loads((m.ASSETS/'wb_keys.json').read_text(encoding='utf-8'))
pre = json.loads((m.ASSETS/'predata_tables.json').read_text(encoding='utf-8'))
print('pre', {k: {'len':len(v),'unique':len(set(v)),'zero':v[0]} for k,v in pre.items()})
for lhs,rhs in [('T_PRE_DATA_OUT0','T_PRE_DATA_IN1'),('T_PRE_DATA_IN0','T_PRE_DATA_OUT1'),('T_PRE_IV0','T_PRE_IV1')]:
    print('inverse',lhs,rhs,all(pre[rhs][pre[lhs][i]]==i for i in range(256)))
for direction in ['enc','dec']:
    model=m.Model(direction,bytes(range(16)),m.parse_key(keys['wb_'+direction+'0']),snapshots=False)
    trace=model.run()
    reads=collections.Counter()
    for x in trace['nonstack_reads']:
        r,o=model.memory.locate(int(x['address'],16),x['width'])
        if not r['name'].startswith('ELF'): continue
        if 0xb250<=int(x['address'],16)<0x6d350: continue
        reads[(x['address'],x['width'],hex(x['value']))]+=1
    print('core',direction,'segments',trace['elf_segments'],'outside_tables',list(reads.items()))
    print('mnemonics',collections.Counter(i.mnemonic for i in model.insns.values()))
    print('wide',[(hex(i.address),i.mnemonic,i.op_str) for i in model.insns.values() if any(model.cs.reg_name(o.reg).startswith(('q','v')) for o in i.operands if o.type==m.ARM64_OP_REG)][:40])
    for keyname in ['wb_enc0','wb_dec0']:
        print('key',keyname,m.parse_key(keys[keyname]).__dict__|{'data':'omitted'})
# Check a genuinely separate decrypt path against literal hello cipher, with no output write.
import base64
enc=bytes.fromhex('a2c97009dfdf370d8c4250de55c14a77')
ci=base64.b64decode('sFbBBn9/qw4cYEF9S1Jk6w==')
i1=bytes(pre['T_PRE_DATA_IN1'][b] for b in ci)
d=m.Model('dec',i1,m.parse_key(keys['wb_dec0']),snapshots=False).run()
raw=bytes.fromhex(d['output_hex'])
plain=bytes(pre['T_PRE_DATA_OUT1'][x ^ pre['T_PRE_IV1'][0]] for x in raw)
print('hello_dec',{'in1':i1.hex(),'equals_enc_output':i1==enc,'core_output':raw.hex(),'plain_mapped':plain.hex(),'error':d['error']})
