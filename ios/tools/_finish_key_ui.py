from pathlib import Path
R=Path(__file__).resolve().parents[1]
def patch(rel, old, new, count=1):
 p=R/rel; t=p.read_text(encoding='utf-8'); assert t.count(old)==count,(rel,old[:60],t.count(old));p.write_text(t.replace(old,new),encoding='utf-8',newline='\n')

p='VehicleBridge/Key/SKBLEManager.h'
patch(p,'@property(nonatomic,readonly,copy) NSString *targetConfigurationStatus;','@property(nonatomic,readonly,copy) NSString *targetConfigurationStatus;\n@property(nonatomic,readonly,nullable) NSNumber *configuredNextCounter;')
p='VehicleBridge/Key/SKBLEManager.m'
patch(p,'- (BOOL)protocolSendEnabled {','- (NSNumber *)configuredNextCounter { return self.targetConfigurationComplete ? _nextCounter : nil; }\n- (BOOL)protocolSendEnabled {')

p='VehicleBridge/VehicleKeyModel.swift'
patch(p,'    @Published private(set) var diagnosticsPageOpen = false','    @Published private(set) var diagnosticsPageOpen = false\n    @Published private(set) var temporarilyPaused = false\n    private let journal = VehicleCommandJournal()')
patch(p,'    var canControl: Bool { protocolSendEnabled && authenticated && !busy && !blockedByDiagnostics }','    var canControl: Bool { protocolSendEnabled && !temporarilyPaused && journal.ready && authenticated && !busy && !blockedByDiagnostics }\n    var journalStatus: String { journal.status }\n    var needsPhysicalReview: Bool { journal.needsPhysicalReview }')
patch(p,'        devices = coordinator.link.devices.compactMap { VehicleKeyDevice($0 as NSDictionary) }','        devices = coordinator.link.devices.compactMap { VehicleKeyDevice($0 as NSDictionary) }\n        journal.select(peerIdentifier: selectedIdentifier)')
patch(p,'            coordinator.invalidateVerification()\n            lastResult = nil\n            message = targetConfigurationStatus','            coordinator.invalidateVerification()\n            if let counter = coordinator.link.configuredNextCounter { try journal.initializeIfAbsent(explicitNextCounter: counter.uint16Value) }\n            lastResult = nil\n            message = targetConfigurationStatus')
patch(p,'    func stopAutomation() {','''    func pauseForTemporaryExit() {
        temporarilyPaused = true
        coordinator.invalidateVerification()
        coordinator.link.disconnect()
        message = "临时下车暂停：已停止扫描、断开并关闭预览；计数与未知结果记录保留。"
        refresh()
    }

    func resumeAfterTemporaryExit() {
        temporarilyPaused = false
        coordinator.invalidateVerification()
        message = "已结束临时暂停；请显式扫描、选择和连接。预览与发送保持关闭，不自动重连。"
        refresh()
    }

    func recordLocalPhysicalReview() {
        guard permitNewOperation(), !hasOutstandingOperations else { return }
        do {
            try journal.recordLocalPhysicalReview()
            message = "已记录您完成现场核对；它不是车辆传感状态，不重发、不重置 counter。"
        } catch { message = error.localizedDescription }
        refresh()
    }

    func stopAutomation() {''')
patch(p,'        if increases && !permitNewOperation() { return }','        if increases && (!permitNewOperation() || temporarilyPaused) { return }')
patch(p,'var canAuthenticate: Bool { protocolSendEnabled && targetConfigurationComplete','var canAuthenticate: Bool { protocolSendEnabled && !temporarilyPaused && journal.ready && targetConfigurationComplete')

p='VehicleBridge/VehicleKeyViews.swift'
patch(p,'    @State private var confirmRemoval = false','    @State private var confirmRemoval = false\n    @State private var importingTarget = false\n    @State private var confirmPhysicalReview = false')
patch(p,'if device.dkeyAdvertised { Text("广播出现 dkey 服务 UUID；待实际 GATT 识别")','if device.configuredServiceAdvertised { Text("广播出现已配置的目标服务；仅为线索，尚未验证")')
patch(p,'Text("本版本已接入 dkey 认证和前台控制流程；当前工程仍待 Xcode 构建、iPhone 与实车核验。Legacy/KA 分支未实现。")','Text("本版本提供只读发现、绑定与阈值预览。目标协议与生命周期仍待核验，认证和控制发送关闭；Legacy/KA 未实现。")')
patch(p,'Text(key.automaticUnlock || key.automaticLock ? "前台策略已启用" : "默认关闭")','Text(key.automaticUnlock || key.automaticLock ? "阈值预览开启 · 无发送" : "阈值预览默认关闭")')
patch(p,'Button("停止自动化并撤销验证", role: .destructive, action: key.stopAutomation)','Button("关闭预览并清除协议记录", role: .destructive, action: key.stopAutomation)')
patch(p,'                } header: { Text("2 · Keychain 绑定") } footer: {','                } header: { Text("3 · Keychain 绑定") } footer: {')
patch(p,'dkey 为 16 或 32 字节十六进制','dkey 为严格 16 字节（32 位 ASCII）十六进制')
patch(p,'                Section {\n                    Text(model.bindingText).font(.footnote)','''                Section {
                    Text(model.targetConfigurationStatus).font(.footnote).foregroundStyle(.orange)
                    Button { importingTarget = true; importing = true } label: { Label("导入当前设备的目标配置 JSON", systemImage: "slider.horizontal.3") }
                        .disabled(!model.canImport)
                    Button("清除本次目标配置", role: .destructive, action: model.clearTargetConfiguration)
                        .disabled(model.hasOutstandingOperations)
                    Text("显式绑定 peripheralIdentifier、serviceUUID、writeUUID、notifyUUID、nextCounter 与协议规则。缺少参数保留未验证状态；不套用参考车型 UUID。")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("2 · 目标配置（无默认车型参数）") } footer: {
                    Text("配置仅保留本次运行；导入配置不打开认证或控制通道，也不重置已记录 counter 或未知结果。")
                }

                Section {
                    Text(model.bindingText).font(.footnote)''')
patch(p,'Button { importing = true } label: { Label("导入并绑定钥匙 JSON"','Button { importingTarget = false; importing = true } label: { Label("导入并绑定钥匙 JSON"')
patch(p,'Text("匹配服务和写入/通知特征后，才执行新随机数交换与认证。每次连接重新认证，不自动重连。")','Text(model.protocolSendEnabled ? "每次连接使用新随机数并重新认证；不自动重连。" : "发送已锁定：参考 codec 仅作离线比较；已验证 Swift 核心与计数/回包生命周期尚未接通。")')
patch(p,'} header: { Text("3 · 显式认证") }','} header: { Text("4 · 显式认证（当前锁定）") }')
patch(p,'Text(model.manualVerified ? "本连接已收到手动解锁与上锁两种协议确认" : "启用自动化前，需在本连接分别完成手动解锁与手动上锁确认")','Text(model.manualACKsConfirmed ? "本连接已收到双向协议 ACK；物理状态仍独立核对" : "尚无双向协议 ACK；ACK 从不作为物理锁态或自动化放行条件")')
patch(p,'model.manualVerified ? Color.green : Color.secondary','model.manualACKsConfirmed ? Color.green : Color.secondary')
patch(p,'} header: { Text("4 · 手动控制") }','} header: { Text("5 · 手动控制（当前锁定）") }')
patch(p,'                Section("所选 GATT 与事件") {','''                Section {
                    Text(model.journalStatus).font(.footnote)
                    if model.needsPhysicalReview {
                        Button("记录已完成本地现场核对") { confirmPhysicalReview = true }
                            .disabled(model.hasOutstandingOperations || model.blockedByDiagnostics)
                    }
                    Text("锁态 / 六门盖 / 静止状态：未验证。协议 ACK 仅代表回包，不证明指令执行或车辆当前状态。")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("本地事务与独立物理状态") }

                Section("所选 GATT 与事件") {''')
patch(p,'case .success(let urls): if let url = urls.first { model.importKey(from: url) }','case .success(let urls): if let url = urls.first { if importingTarget { model.importTarget(from: url) } else { model.importKey(from: url) } }')
patch(p,'            .alert("移除本应用绑定钥匙？", isPresented: $confirmRemoval) {','''            .confirmationDialog("确认已在车辆旁核实实际门锁与环境？", isPresented: $confirmPhysicalReview, titleVisibility: .visible) {
                Button("记录本地现场核对", action: model.recordLocalPhysicalReview)
                Button("取消", role: .cancel) {}
            } message: { Text("此操作只记录您的核对，不测量门锁，不重发命令，也不重置 counter 或证明上次指令执行。") }
            .alert("移除本应用绑定钥匙？", isPresented: $confirmRemoval) {''')
patch(p,'Toggle("靠近自动解锁"','Toggle("预览靠近解锁门槛（不发送）"')
patch(p,'Toggle("远离自动上锁"','Toggle("预览远离上锁门槛（不发送）"')
patch(p,'.disabled(!model.automaticUnlock && (!model.manualVerified || model.busy || model.blockedByDiagnostics))','.disabled(!model.automaticUnlock && (model.temporarilyPaused || model.blockedByDiagnostics))')
patch(p,'.disabled(!model.automaticLock && (!model.manualVerified || model.busy || model.blockedByDiagnostics))','.disabled(!model.automaticLock && (model.temporarilyPaused || model.blockedByDiagnostics))')
patch(p,'Button("停止自动化并撤销验证", role: .destructive, action: model.stopAutomation)','Button("关闭预览并清除协议记录", role: .destructive, action: model.stopAutomation)')
patch(p,'Text(model.manualVerified ? "本连接已完成手动双向确认" : "尚待本连接的手动解锁与上锁确认").font(.caption)','''Text("自动发送关闭：静止、六门盖、真实锁态、命令关联与现场验证尚未齐备。协议 ACK 不解锁这些条件。").font(.caption)
                    if model.temporarilyPaused {
                        Button("结束临时暂停（不重连）", action: model.resumeAfterTemporaryExit)
                    } else {
                        Button("临时下车暂停", action: model.pauseForTemporaryExit)
                    }''')
patch(p,'Text("前台自动化 · 默认关闭")','Text("前台阈值预览 · 默认关闭")')
patch(p,'Text("稳定远离 4 秒后才准备靠近解锁；稳定靠近 2 秒。离开上锁要求本次策略启用后有确认的解锁和新鲜靠近观察。冷却 30 秒，RSSI 超过 4 秒即过期。断连不触发上锁。后台会断开并撤销验证，回前台需重新连接。")','Text("只预览稳定靠近 2 秒与远离 4 秒的信号门槛，RSSI 超过 4 秒即过期，不生成或发送车辆指令。可在钥匙页显式扫描后查看所选设备信号；后台、设备切换或临时暂停均关闭预览。")')
patch(p,'Button("保存阈值并关闭自动化")','Button("保存阈值并关闭预览")')
patch(p,'更改配置会撤销自动化和手动验证。','更改配置会关闭预览并清除本连接协议 ACK 记录。')
patch(p,'Text("dkey 协议参考开源实现；Legacy/KA 未实现。Xcode 构建、签名安装、真机 BLE 和实车兼容性待验证。")','Text("dkey 协议参考源码已隔离；认证与控制发送锁定，自动化仅阈值预览。Legacy/KA 未实现。Xcode、签名安装、真机 BLE 和实车兼容性待验证。")')
print('KEY_UI_AND_JOURNAL_ADAPTER_PATCH_PASS')
