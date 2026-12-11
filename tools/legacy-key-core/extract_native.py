"""Read-only extraction of the supplied Legacy native evidence. No SO execution.
Outputs stay beside this script. Python 3.12 + capstone; no pyelftools needed.
"""
from pathlib import Path
import argparse, hashlib, json, re, struct
from capstone import Cs, CS_ARCH_ARM64, CS_MODE_LITTLE_ENDIAN

DEFAULT = Path(r'D:\RJ\AI\AIII\vehicle-app-review-20261208')
OUT = Path(__file__).resolve().parent

def extract(root):
    ev = root / 'phone-key-recovery/native-ble'
    original = root / 'unpacked/apk/lib/arm64-v8a/libJniBtLib.so'
    restored = ev / 'arm64-v8a-static-restored.bin'
    blob = restored.read_bytes()
    orig = original.read_bytes()
    syms = json.loads((ev / 'arm64-v8a-symbols.json').read_text('utf-8'))
    rels = json.loads((ev / 'arm64-v8a-relocations.json').read_text('utf-8'))
    relmap = {int(r['va'], 16):r for r in rels}
    names = {int(s['va'],16):s['name'] for s in syms if s['name'] and int(s['va'],16)}
    byname = {s['name']:s for s in syms}
    md = Cs(CS_ARCH_ARM64, CS_MODE_LITTLE_ENDIAN)
    md.detail = True
    md.skipdata = True
    # The restored image preserves the original file layout; derive PT_LOADs
    # independently from the immutable ELF header rather than assuming VA==offset.
    phoff = struct.unpack_from('<Q', orig, 32)[0]
    phentsize, phnum = struct.unpack_from('<HH', orig, 54)
    loads=[]
    for i in range(phnum):
        typ, flags, off, va, pa, filesz, memsz, align = struct.unpack_from('<IIQQQQQQ',orig,phoff+i*phentsize)
        if typ == 1: loads.append((va, off, filesz))
    def offat(va):
        for base, off, size in loads:
            if base <= va < base+size: return off + va-base
        return None
    def insns(va,size):
        off=offat(va)
        return list(md.disasm(blob[off:off+size], va)) if off is not None else []
    # Resolve AArch64 PLT ADRP/LDR GOT address into the supplied relocation table.
    plt={}
    for va in range(0x24dc0,0x26320,16):
        ii=insns(va,16)
        if len(ii)>=2 and ii[0].mnemonic=='adrp' and ii[1].mnemonic=='ldr':
            page=ii[0].operands[1].imm
            slot=page+ii[1].operands[1].mem.disp
            if slot in relmap: plt[va]=relmap[slot]['symbol']+'@plt'
    pattern=re.compile(r'(KaUtils|KaFrame|Ikey|VerifyCode|[sS]ocG2|parseG2|parseVersion|VersionFrame|WakeUpFrame|UserIdFrame|PwdFrame|UserInfoAuthPass|parseUserAuthResult|getUserIdArray|getPwdMd5Array|parseDataInfoFromRecvFrameWithCheckCrc|createCtrlCmdFrame|parseCtrlCmdResult|parseRespTypeCode|parseCmdType|encryptBuffer|decryptBuffer|[Tt][Ee][Aa]|crc32|rand|Random|bluetoothVersion|BluetoothVersion|getBleProtocol|getBtResponseCode(KA|Version|BtKeyUserInfo))')
    selected=[s for s in syms if s['type']=='TYPE.FUNC' and s['size'] and pattern.search(s['name'])]
    selected.sort(key=lambda s:int(s['va'],16))
    text=['# Read-only disassembly of restored Legacy functions; file offsets from original PT_LOAD.']
    index=[]
    for s in selected:
        va=int(s['va'],16); size=s['size']; off=offat(va)
        text += ['',f"## {s['name']} VA {va:#x} file {off:#x} size {size:#x}"]
        index.append({'name':s['name'],'va':s['va'],'size':size,'first_line':len(text)})
        previous=None
        for ins in insns(va,size):
            ann=[]
            if ins.mnemonic in ('bl','b') and ins.operands and ins.operands[0].type==2:
                dest=ins.operands[0].imm
                if dest in plt: ann.append(plt[dest])
                elif dest in names: ann.append(names[dest])
            # Only adjacent ADRP/LDR pairs are annotated. Longer-range tracking
            # needs register liveness; retaining a page across JNI ldr x8,[x8]
            # would create plausible but false GOT comments.
            if (previous is not None and previous.mnemonic=='adrp' and
                    ins.mnemonic=='ldr' and len(ins.operands)>1 and
                    ins.operands[1].type==3):
                mem=ins.operands[1].mem
                page=previous.operands[1].imm
                if mem.base==previous.operands[0].reg and page+mem.disp in relmap:
                    rel=relmap[page+mem.disp]
                    ann.append(f"GOT {page+mem.disp:#x}: {rel['symbol']} + {rel['addend']:#x}")
            text.append(f"{ins.address:#08x}: {ins.bytes.hex()}  {ins.mnemonic} {ins.op_str}"+(' ; '+'; '.join(ann) if ann else ''))
            previous=ins
    (OUT/'native-disassembly.txt').write_text('\n'.join(text)+'\n','utf-8')
    manifest={'inputs':[], 'loads':loads,'functions':index, 'plt':{hex(k):v for k,v in plt.items()}}
    for path in [original, restored,ev/'arm64-v8a-symbols.json',ev/'arm64-v8a-relocations.json']:
        data=path.read_bytes(); manifest['inputs'].append({'path':str(path),'bytes':len(data),'sha256':hashlib.sha256(data).hexdigest()})
    (OUT/'native-index.json').write_text(json.dumps(manifest,indent=2)+'\n','utf-8')
    print(json.dumps({'functions':len(selected),'lines':len(text),'plt_entries':len(plt),'output':str(OUT/'native-disassembly.txt'),'inputs':manifest['inputs']},indent=2))

if __name__=='__main__':
    ap=argparse.ArgumentParser();ap.add_argument('--evidence-root',type=Path,default=DEFAULT)
    extract(ap.parse_args().evidence_root)
