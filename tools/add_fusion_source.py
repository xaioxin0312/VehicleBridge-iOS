from pathlib import Path
p = Path(__file__).resolve().parents[1] / 'ios' / 'VehicleBridge.xcodeproj' / 'project.pbxproj'
s = p.read_text()
if 'BYDFusionView.swift in Sources' not in s:
    s = s.replace('/* Begin PBXBuildFile section */\n', '/* Begin PBXBuildFile section */\n\t\tA10000000000000000000077 /* BYDFusionView.swift in Sources */ = {isa = PBXBuildFile; fileRef = A20000000000000000000077 /* BYDFusionView.swift */; };\n', 1)
    s = s.replace('/* Begin PBXFileReference section */\n', '/* Begin PBXFileReference section */\n\t\tA20000000000000000000077 /* BYDFusionView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = BYDFusionView.swift; sourceTree = "<group>"; };\n', 1)
    marker = 'A20000000000000000000076, A40000000000000000000003,); path = VehicleBridge;'
    s = s.replace(marker, 'A20000000000000000000076, A20000000000000000000077, A40000000000000000000003,); path = VehicleBridge;', 1)
    marker = 'A10000000000000000000076); runOnlyForDeploymentPostprocessing = 0; };'
    s = s.replace(marker, 'A10000000000000000000076, A10000000000000000000077); runOnlyForDeploymentPostprocessing = 0; };', 1)
p.write_text(s)
print(p)
