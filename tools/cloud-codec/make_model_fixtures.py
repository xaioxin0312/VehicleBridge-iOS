"""Generate read-only Python-model cross-check cases into this new tools directory.

Never invokes frozen scripts' main functions or writes to their evidence tree.
"""
from __future__ import annotations
import argparse
import base64
import hashlib
import json
from pathlib import Path
import random
import sys

sys.dont_write_bytecode=True
HERE=Path(__file__).resolve().parent

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--evidence',required=True,type=Path)
    a=p.parse_args()
    sys.path.insert(0,str(a.evidence.resolve()))
    import arm64_model as m
    import run_static_wrapper as wrapper
    pre=json.loads((m.ASSETS/'predata_tables.json').read_text(encoding='utf-8'))
    key_json=json.loads((m.ASSETS/'wb_keys.json').read_text(encoding='utf-8'))
    keys={name:m.parse_key(text) for name,text in key_json.items()}
    rng=random.Random(0x5741544348)
    counts={'blocks':0}
    last_stats={}
    def block(key,data):
        direction='dec' if 'dec' in key else 'enc'
        trace=m.Model(direction,data,keys[key],snapshots=False).run()
        assert trace['error'] is None and trace['returned'] and trace['stack_restored'],trace['error']
        counts['blocks']+=1
        last_stats.update(steps=trace['steps'],dispatches=trace['dispatch_count'],
                          key_bytes_read=sum(x['width'] for x in trace['key_reads']),
                          stack_restored=int(trace['stack_restored']),fault_pc=0)
        return bytes.fromhex(trace['output_hex'])
    def mapbytes(data,name): return bytes(pre[name][x] for x in data)
    def cbc(key,data,iv):
        out=bytearray();previous=iv;dec='dec' in key
        for p in range(0,len(data),16):
            chunk=data[p:p+16]
            result=block(key,chunk if dec else bytes(a^b for a,b in zip(chunk,previous)))
            out.extend(bytes(a^b for a,b in zip(result,previous)) if dec else result)
            previous=chunk if dec else result
        return bytes(out)
    blob=m.ELF_PATH.read_bytes()
    def encode(data):
        mapped=mapbytes(data,'T_PRE_DATA_IN0');pad=16-len(data)%16
        padded=mapped+bytes([blob[0xb250+pad]])*pad
        encrypted=cbc('wb_enc0',padded,mapbytes(bytes(16),'T_PRE_IV0'))
        return 'F'+base64.b64encode(mapbytes(encrypted,'T_PRE_DATA_OUT0')).decode('ascii')
    def decrypt_prefix(envelope,append_suffix=False):
        ciphertext=base64.b64decode(envelope[1:])
        mapped=mapbytes(ciphertext,'T_PRE_DATA_IN1')
        if append_suffix: mapped+=bytes(256)
        raw=cbc('wb_dec0',mapped,mapbytes(bytes(16),'T_PRE_IV1'))
        return mapbytes(raw[:len(ciphertext)],'T_PRE_DATA_OUT1')
    def dex_strip(mapped):
        n=mapped[-1] or 256
        return mapped[:-n] if len(mapped)>n else mapped
    result={'kind':'bounded_static_model_crosscheck_fixtures','native_execution':False,
            'source_sha256':hashlib.sha256(blob).hexdigest(),'maps':pre,
            'blocks':[],'cbc':[],'envelopes':[],'synthetic_padding':[], 'decrypt_evidence':[]}
    fixed=json.loads((m.HERE/'cases.json').read_text(encoding='utf-8'))
    for index,key in enumerate(('wb_enc0','wb_enc1','wb_dec0','wb_dec1')):
        inputs=[bytes(range(16)),bytes(16),bytes([255])*16]+[rng.randbytes(16) for _ in range(9)]
        for n,data in enumerate(inputs):
            output=block(key,data)
            if n<2:
                saved=next(x for x in fixed if x['key_name']==key and x['case']==('fixed' if n==0 else 'zero'))
                assert output.hex()==saved['output_hex']
            result['blocks'].append({'key':index,'input_hex':data.hex(),'output_hex':output.hex(),
                                     **last_stats})
        for length in (16,32,80):
            data=rng.randbytes(length);iv=rng.randbytes(16)
            result['cbc'].append({'key':index,'input_hex':data.hex(),'iv_hex':iv.hex(),'output_hex':cbc(key,data,iv).hex()})
    saved=json.loads((m.HERE/'static-wrapper-results.json').read_text(encoding='utf-8'))
    for probe in saved['probes']:
        data=probe['wrapped'].encode('utf-8');actual=encode(data)
        assert actual==probe['embedded_expected']
        mapped=decrypt_prefix(actual)
        assert dex_strip(mapped)==data
        result['envelopes'].append({'label':probe['label'],'input_hex':data.hex(),'encoded':actual,'embedded_expected':True})
        result['decrypt_evidence'].append({'label':probe['label'],'mapped_plain_hex':mapped.hex(),
            'dex_out1_hex':dex_strip(mapped).hex(),'padding':mapped[-1],'matches_embedded_plaintext':True})
    # Full 16-block artificial suffix was independently evaluated once; its first
    # original block matches the optimized prefix-only model byte for byte.
    hello=result['envelopes'][0]['encoded']
    result['decrypt_suffix_prefix_equal']=decrypt_prefix(hello,True)==decrypt_prefix(hello)
    assert result['decrypt_suffix_prefix_equal']
    lengths=(0,1,2,3,14,15,16,17,30,31,32,33,47,48,49,63,64,65,127,128,129,255,256,257,513)
    for length in lengths:
        data=(bytes(range(256))*3)[:length]
        actual=encode(data);mapped=decrypt_prefix(actual)
        pad=mapped[-1]
        assert 1<=pad<=16 and mapped[-pad:]==bytes([pad])*pad and mapped[:-pad]==data
        result['envelopes'].append({'label':'bytes_'+str(length),'input_hex':data.hex(),'encoded':actual,'embedded_expected':False})
        if length==0:
            result['empty_dex_out1_hex']=dex_strip(mapped).hex()
            result['empty_strict_decode_hex']=''
    for label,plain in [('utf8','迪联管家 🚗\u0000 watch'.encode()),('all256',bytes(range(256)))]:
        actual=encode(plain);mapped=decrypt_prefix(actual)
        assert mapped[:-mapped[-1]]==plain
        result['envelopes'].append({'label':label,'input_hex':plain.hex(),'encoded':actual,'embedded_expected':False})
    # Chosen padded-domain plaintext creates deterministic malformed padding.
    # Independent raw CBC / PRE maps, not byte flips guessed against a cipher.
    for label,padded in [('zero',b'x'*15+b'\0'),('seventeen',b'x'*15+b'\x11'),
                         ('mismatch',b'x'*12+b'\x04\x04\x03\x04'),
                         ('overlarge',b'x'*15+b'\xff')]:
        encrypted=cbc('wb_enc0',mapbytes(padded,'T_PRE_DATA_IN0'),mapbytes(bytes(16),'T_PRE_IV0'))
        envelope='F'+base64.b64encode(mapbytes(encrypted,'T_PRE_DATA_OUT0')).decode()
        assert decrypt_prefix(envelope)==padded
        result['synthetic_padding'].append({'label':label,'encoded':envelope,'mapped_plain_hex':padded.hex(),'expected_status':7})
    result['model_blocks_evaluated']=counts['blocks']
    output=HERE/'model-fixtures.json'
    output.write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n',encoding='utf-8',newline='\n')
    print(json.dumps({'output':str(output),'model_blocks':counts['blocks'],'block_cases':len(result['blocks']),
        'cbc_cases':len(result['cbc']),'envelope_cases':len(result['envelopes']),
        'independent_decrypt_expected':len(result['decrypt_evidence']),
        'appended_256_zero_prefix_equal':result['decrypt_suffix_prefix_equal']},indent=2),flush=True)

if __name__=='__main__': main()
