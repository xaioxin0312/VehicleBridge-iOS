"""Independent, deterministic synthetic Legacy model. Stdlib only.
Not imported from the C implementation. No APK/SO execution or transport.
"""
from pathlib import Path
import json, random, struct, zlib

OUT = Path(__file__).resolve().parent
MASK = 0xffffffff

def crc8(data):
    # Polynomial long division, independent of the C bit recurrence.
    rem = 0
    for value in data:
        rem ^= value << 8
        for bit in range(15, 7, -1):
            if rem & (1 << bit):
                rem ^= 0x107 << (bit - 8)
        rem = (rem & 255) << 8
    return rem >> 8

def crc32(data): return zlib.crc32(data) & MASK

def tea(block, keys, decrypt=False):
    a, b = struct.unpack('>II', block)
    sums = (0x9e3779b9, 0x3c6ef372, 0xdaa66d2b, 0x78dde6e4)
    def mix(v, x, y, s):
        return (((v << 4) + x) & MASK) ^ ((v+s) & MASK) ^ (((v >> 5)+y) & MASK)
    for s in reversed(sums) if decrypt else sums:
        if decrypt:
            b = (b - mix(a, keys[2], keys[3], s)) & MASK
            a = (a - mix(b, keys[0], keys[1], s)) & MASK
        else:
            a = (a + mix(b, keys[0], keys[1], s)) & MASK
            b = (b + mix(a, keys[2], keys[3], s)) & MASK
    return struct.pack('>II', a, b)

def crypt16(data, keys, decrypt=False):
    chain = b'\xff'*8
    result = b''
    for pos in (0,8):
        block = data[pos:pos+8]
        if decrypt:
            result += bytes(x^y for x,y in zip(tea(block,keys,True),chain))
            chain = block
        else:
            chain = tea(bytes(x^y for x,y in zip(block,chain)),keys)
            result += chain
    return result

def pwd14(hexvalue):
    data = bytes.fromhex(hexvalue)
    assert len(data) in (14,16)
    return data if len(data)==14 else data[:10] + struct.pack('>I',crc32(data[10:]))

def keys_for(p1,p2,exponent,g2):
    g1 = pow(p1,exponent,p2)
    return [crc32(struct.pack('>H',v)) for v in (pow(g2,exponent,p2),p1^p2,g1,g2)]

def outbound(payload,keys=None):
    assert len(payload)==15
    prefix = b'\x5b\xb5' if keys else b'\x5a\xa5'
    body = payload + bytes([crc8(prefix+payload)])
    return prefix+(crypt16(body,keys) if keys else body)+b'\xf5\xfa'

def inbound(payload,keys=None):
    assert len(payload)<=15
    payload = payload.ljust(15,b'\xff')
    prefix = b'\xb5\x5b' if keys else b'\xa5\x5a'
    body = payload+bytes([crc8(prefix+payload)])
    return prefix+(crypt16(body,keys) if keys else body)+b'\xf5\xfa'

def example():
    uid=b'12345678901'; rawhex='00112233445566778899aabbccddeeff'; pwd=pwd14(rawhex)
    p1,p2,r,g2=101,307,19,211
    g1=pow(p1,r,p2);keys=keys_for(p1,p2,r,g2)
    nonce=bytes(range(13));noise=bytes.fromhex('a0a1a2a3a4a5')
    ka=b'\xd0'+noise[:2]+struct.pack('>H',p1)+noise[2:4]+struct.pack('>H',p2)+noise[4:]+struct.pack('>H',g1)+b'\xff\xff'
    verify=crc32(struct.pack('>I',g1)+uid+pwd)
    credential_crc=crc32(uid+pwd)
    control=lambda cmd,serial:outbound(b'\xe5'+bytes([cmd])+struct.pack('>H',serial)+bytes([0 if cmd==3 else 255])+b'\xff'*6+struct.pack('>I',credential_crc),keys)
    frames={
        'wake':bytes.fromhex('5aa5d50000f5fa'),
        'version':outbound(b'\xd1\x01'+nonce), 'ka':outbound(ka),
        'user':outbound(b'\xe1'+uid+b'\xff'*3,keys),
        'password':outbound(b'\xe2'+pwd,keys),
        'control3':control(3,0x1234),'control4':control(4,0),
        'rx_version':inbound(b'\x22\x01'),
        'rx_ka':inbound(b'\x20\x97\x68'+struct.pack('>HI',g2,verify)),
        'rx_auth':inbound(b'\x21\xe2\x01',keys),
        'rx_auth_plain':inbound(b'\x21\xe2\x01'),
        'rx_control':inbound(b'\x24\xe5\x03\x01',keys),
        'rx_control_plain':inbound(b'\x24\xe5\x03\x01'),
        'rx_control_wrong_echo':inbound(b'\x24\xe5\x04\x01',keys),
        'rx_control_reject':inbound(b'\x24\xe5\x03\x00',keys),
    }
    return dict(uid=uid.hex(),pwd_hex=rawhex,pwd14=pwd.hex(),p1=p1,p2=p2,exponent=r,g1=g1,g2=g2,
                verify=verify,credential_crc=credential_crc,keys=keys,
                frames={k:v.hex() for k,v in frames.items()})

def vectors():
    rng=random.Random(0x4c4547414359)
    result={'kind':'synthetic model vectors; not vehicle traces','example':example(),'crypto':[],'ka':[],'crc':[]}
    for _ in range(256):
        key=[rng.getrandbits(32) for _ in range(4)];plain=rng.randbytes(16)
        cipher=crypt16(plain,key)
        assert crypt16(cipher,key,True)==plain
        result['crypto'].append(dict(keys=key,plain=plain.hex(),cipher=cipher.hex()))
    primes=(11,13,17,101,307,65521)
    for _ in range(256):
        p1,p2=rng.sample(primes,2);exponent=rng.randint(2,65535);g2=rng.randint(1,65535)
        result['ka'].append(dict(p1=p1,p2=p2,exponent=exponent,g2=g2,g1=pow(p1,exponent,p2),keys=keys_for(p1,p2,exponent,g2)))
    for n in (0,1,2,15,16,17,20,25,29,255,256,1024):
        data=rng.randbytes(n);result['crc'].append(dict(data=data.hex(),crc8=crc8(data),crc32=crc32(data)))
    return result

def write_outputs():
    result=vectors();(OUT/'vectors.json').write_text(json.dumps(result,indent=2)+'\n','utf-8')
    ex=result['example'];lines=['/* Generated by the independent Python model. Synthetic only. */','#ifndef LK_TEST_VECTORS_H','#define LK_TEST_VECTORS_H']
    arrays={k:bytes.fromhex(ex[k]) for k in ('uid','pwd14')}
    arrays.update({k:bytes.fromhex(v) for k,v in ex['frames'].items()})
    for name,data in arrays.items():
        lines.append('static const uint8_t V_'+name+'['+str(len(data))+']={'+','.join('0x%02x'%x for x in data)+'};')
    lines += ['#define V_VERIFY UINT32_C(%d)'%ex['verify'],'#define V_CREDENTIAL_CRC UINT32_C(%d)'%ex['credential_crc'],
              'static const uint32_t V_KEYS[4]={'+','.join('UINT32_C(%d)'%k for k in ex['keys'])+'};',
              'typedef struct { uint32_t k[4]; uint8_t p[16],c[16]; } CryptoVector;',
              'static const CryptoVector V_CRYPTO[]={']
    for v in result['crypto']:
        group=lambda seq:'{'+','.join(str(x)+'u' for x in seq)+'}'
        lines.append('{'+group(v['keys'])+','+group(bytes.fromhex(v['plain']))+','+group(bytes.fromhex(v['cipher']))+'},')
    lines+=['};','typedef struct { uint16_t p1,p2,r,g1,g2; uint32_t k[4]; } KAVector;','static const KAVector V_KA[]={']
    for v in result['ka']:
        lines.append('{'+','.join(str(v[k])+'u' for k in ('p1','p2','exponent','g1','g2'))+',{'+','.join(str(x)+'u' for x in v['keys'])+'}},')
    lines+=['};','#endif']
    (OUT/'test_vectors.h').write_text('\n'.join(lines)+'\n','utf-8')
    print(json.dumps({'example':ex,'crypto_vectors':len(result['crypto']),'ka_vectors':len(result['ka']),'crc_vectors':len(result['crc'])},indent=2))
if __name__=='__main__':write_outputs()
