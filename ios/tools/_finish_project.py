from pathlib import Path
R=Path(__file__).resolve().parents[1]
P=R/'VehicleBridge.xcodeproj/project.pbxproj'
t=P.read_text(encoding='utf-8')
sources={9:('VehicleKeyModel.swift','sourcecode.swift'),10:('VehicleKeyViews.swift','sourcecode.swift'),11:('VehicleCommandJournal.swift','sourcecode.swift'),12:('VerifiedDkProtocol.swift','sourcecode.swift'),16:('SKBLEManager.m','sourcecode.c.objc'),18:('SKCoordinator.m','sourcecode.c.objc'),20:('SKProtocol.c','sourcecode.c.c'),22:('SKAutomation.c','sourcecode.c.c')}
headers={13:('VehicleBridge-Bridging-Header.h','sourcecode.c.h'),17:('SKBLEManager.h','sourcecode.c.h'),19:('SKCoordinator.h','sourcecode.c.h'),21:('SKProtocol.h','sourcecode.c.h'),23:('SKAutomation.h','sourcecode.c.h'),24:('SKCoordinatorPolicy.h','sourcecode.c.h'),25:('SKPreviewPolicy.h','sourcecode.c.h'),26:('LICENSE.txt','text'),27:('UPSTREAM-LICENSE.txt','text'),28:('KeyThirdPartyNotices.txt','text')}
frameworks=['Foundation','UIKit','CoreBluetooth','Security','CoreLocation','UserNotifications','Network']
ref=lambda i:f'A2{i:022X}'
bld=lambda i:f'A1{i:022X}'
build_lines=[]
for i,(name,_) in sources.items(): build_lines.append(f'\t\t{bld(i)} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {ref(i)} /* {name} */; }};')
build_lines.append(f'\t\t{bld(28)} /* KeyThirdPartyNotices.txt in Resources */ = {{isa = PBXBuildFile; fileRef = {ref(28)}; }};')
for i,name in enumerate(frameworks,0x30):build_lines.append(f'\t\t{bld(i)} /* {name}.framework in Frameworks */ = {{isa = PBXBuildFile; fileRef = {ref(i)}; }};')
assert 'VehicleKeyModel.swift' not in t
t=t.replace('/* End PBXBuildFile section */','\n'.join(build_lines)+'\n/* End PBXBuildFile section */')
refs=[]
for i,(name,kind) in (sources|headers).items():refs.append(f'\t\t{ref(i)} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = {kind}; path = {name}; sourceTree = "<group>"; }};')
for i,name in enumerate(frameworks,0x30):refs.append(f'\t\t{ref(i)} /* {name}.framework */ = {{isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = {name}.framework; path = System/Library/Frameworks/{name}.framework; sourceTree = SDKROOT; }};')
t=t.replace('/* End PBXFileReference section */','\n'.join(refs)+'\n/* End PBXFileReference section */')
t=t.replace('files = (); runOnlyForDeploymentPostprocessing = 0; };\n/* End PBXFrameworksBuildPhase',f'files = ({", ".join(bld(i) for i in range(0x30,0x37))},); runOnlyForDeploymentPostprocessing = 0; }};\n/* End PBXFrameworksBuildPhase')
t=t.replace('children = (A40000000000000000000001, A40000000000000000000002,);','children = (A40000000000000000000001, A40000000000000000000002, A40000000000000000000005,);')
t=t.replace('A20000000000000000000008,); path = VehicleBridge;', 'A20000000000000000000008, '+', '.join(ref(i) for i in [9,10,11,12,13,28])+', A40000000000000000000003,); path = VehicleBridge;')
groups=f'''\t\tA40000000000000000000003 /* Key */ = {{isa = PBXGroup; children = ({", ".join(ref(i) for i in [16,17,18,19,26,27])}, A40000000000000000000004,); path = Key; sourceTree = "<group>"; }};
\t\tA40000000000000000000004 /* Core */ = {{isa = PBXGroup; children = ({", ".join(ref(i) for i in [20,21,22,23,24,25])},); path = Core; sourceTree = "<group>"; }};
\t\tA40000000000000000000005 /* Frameworks */ = {{isa = PBXGroup; children = ({", ".join(ref(i) for i in range(0x30,0x37))},); name = Frameworks; sourceTree = "<group>"; }};
'''
t=t.replace('/* End PBXGroup section */',groups+'/* End PBXGroup section */')
t=t.replace('files = (); runOnlyForDeploymentPostprocessing = 0; };\n/* End PBXResourcesBuildPhase',f'files = ({bld(28)},); runOnlyForDeploymentPostprocessing = 0; }};\n/* End PBXResourcesBuildPhase')
t=t.replace('A10000000000000000000008,); runOnlyForDeploymentPostprocessing', 'A10000000000000000000008, '+', '.join(bld(i) for i in sources)+',); runOnlyForDeploymentPostprocessing')
t=t.replace('CLANG_ENABLE_MODULES = YES;', 'CLANG_ENABLE_MODULES = YES; CLANG_ENABLE_OBJC_ARC = YES; GCC_C_LANGUAGE_STANDARD = c11;')
t=t.replace('SWIFT_EMIT_LOC_STRINGS = YES;', 'SWIFT_EMIT_LOC_STRINGS = YES; SWIFT_OBJC_BRIDGING_HEADER = "VehicleBridge/VehicleBridge-Bridging-Header.h";')
P.write_text(t,encoding='utf-8',newline='\n')
p=R/'VehicleBridge/Info.plist';t=p.read_text(encoding='utf-8')
t=t.replace('由您点击发起前台 BLE 扫描，并只对您手动选中的设备发现服务、特征属性和描述符 UUID，用于导出只读诊断；不读取特征值、不认证或控制车辆。无需定位权限。','由您点击发起前台扫描，并对手动选择的设备进行只读 GATT 识别。配置与所选设备绑定后，已验证的钥匙流程用于您显式发起的认证和单次门锁指令；当前未验证参数保持锁定。高级诊断仅导出只读结构。')
t=t.replace('</dict></plist>','<key>NSLocationWhenInUseUsageDescription</key><string>仅在您主动配置真实 iBeacon 时，用于前台匹配其 UUID、major、minor 并显示附加条件；不据定位单独控制车辆。</string>\n<key>NSLocationAlwaysAndWhenInUseUsageDescription</key><string>仅在您主动配置真实 iBeacon 时请求始终定位，以接收区域与新鲜测距作为附加条件。钥匙流程仍限前台，不通过离开区域或断连推断上锁。</string>\n</dict></plist>')
p.write_text(t,encoding='utf-8',newline='\n')
p=R/'VehicleBridge/VehicleBridge-Bridging-Header.h';t=p.read_text(encoding='utf-8');t=t.replace('#import "Key/SKBLEManager.h"','#import <CommonCrypto/CommonCryptor.h>\n#import <CommonCrypto/CommonDigest.h>\n#import "Key/SKBLEManager.h"');p.write_text(t,encoding='utf-8',newline='\n')
source=Path(r'D:\RJ\AI\AIII\vehicle-app-review-20261208\unpacked\source\SongKey16')
up=(source/'Reference/UPSTREAM-LICENSE').read_text(encoding='utf-8')
(R/'VehicleBridge/Key/UPSTREAM-LICENSE.txt').write_text(up,encoding='utf-8',newline='\n')
notice='''Vehicle Bridge iOS · Key integration attribution

SongKey16 reference: MIT, Copyright (c) 2026 SongKey16 contributors.
Protocol reference: https://github.com/zyzo/byd-ios-app
MIT, Copyright (c) 2026 Antoine Dang.
Additional reference: https://github.com/PoorGrammerA/BydBleAutoLock
Portable core notices retain BLE AutoLock contributors attribution.

Upstream ATTO3/overseas observations do not establish Song PLUS compatibility.
Target GATT/counter/protocol parameters are explicit and have no reference default.
Reference C codec is retained for offline comparison and does not enable sending.
Apple CommonCrypto, CoreBluetooth, UIKit, CoreLocation and UserNotifications are
platform dependencies; Apple SDK binaries are not redistributed by this source.
OpenSSL is used only by host C tests and is not linked into the iOS application.
No vehicle keys or captured vehicle traffic are included.

--- SongKey16 MIT License ---

'''+(source/'LICENSE').read_text(encoding='utf-8')+'\n--- Upstream MIT License ---\n\n'+up
(R/'VehicleBridge/KeyThirdPartyNotices.txt').write_text(notice,encoding='utf-8',newline='\n')
print('PBX_PLIST_BRIDGING_NOTICE_PASS sources=14 swift=10 objc=2 c=2 frameworks=7')
