import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct VehicleOverviewView: View {
    @ObservedObject var key: VehicleKeyModel
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var local: LocalVehicleModel
    let openKey: () -> Void
    let openMQTT: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(spacing: 12) {
                        Image(systemName: "car.side.fill").font(.system(size: 78, weight: .light)).foregroundStyle(.teal)
                        Text("我的车辆").font(.title2.bold())
                        Text("宋 PLUS DM-i · 协议适配测试").font(.subheadline).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Label(key.authenticated ? "BLE 已认证" : "BLE 未认证", systemImage: key.authenticated ? "checkmark.shield.fill" : "shield")
                                .foregroundStyle(key.authenticated ? Color.green : Color.secondary)
                            Text("·")
                            Text(key.signalRSSI.map { "\($0) dBm" } ?? "信号未采样")
                        }.font(.caption)
                    }.frame(maxWidth: .infinity).padding(.vertical, 22)
                        .background(.thinMaterial).clipShape(RoundedRectangle(cornerRadius: 24))

                    GroupBox("蓝牙钥匙") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(key.status).font(.subheadline)
                            Text(key.bindingText).font(.caption).foregroundStyle(.secondary)
                            Button(action: openKey) { Label("打开钥匙与手动控制", systemImage: "key.fill") }
                                .buttonStyle(.borderedProminent)
                            Text("车辆真实门锁、车门、车速：未采集。协议确认请在钥匙页查看，物理状态请现场核实。")
                                .font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    GroupBox("远程状态 · MQTT") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(mqtt.localDemo ? "本地演示快照" : mqtt.status.text).font(.subheadline)
                            if let date = mqtt.receivedAt {
                                Text("\(mqtt.localDemo ? "本地生成" : "本机接收")：\(date.formatted(date: .numeric, time: .standard))")
                                    .font(.caption).foregroundStyle(.secondary)
                                TimelineView(.periodic(from: .now, by: 1)) { context in
                                    let age = max(0, Int(context.date.timeIntervalSince(date)))
                                    Text(mqtt.localDemo ? "演示内容仅在本机生成" : "距最近有效收包 \(age) 秒；收包时间不证明车辆在线")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if let state = mqtt.state {
                                HStack {
                                    metric("电量", value: state.metrics["socPct"], unit: "%")
                                    metric("续航", value: state.metrics["batteryRangeKm"], unit: "km")
                                    metric("速度", value: state.metrics["speedKph"], unit: "km/h")
                                }
                            } else {
                                Text("尚无有效远程状态。连接您配置的 broker，或在详情页载入本地演示。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Button(action: openMQTT) { Label("MQTT 连接与完整状态", systemImage: "network") }
                                .buttonStyle(.bordered)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    GroupBox("局域网车机") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(local.running ? local.status : "局域网监听已停止").font(.subheadline)
                            Text("手机监听 TCP 5366 / UDP 19321；车机主动连接手机。").font(.caption).foregroundStyle(.secondary)
                            NavigationLink { LocalVehicleView(model: local, pairing: mqtt.pairing) }
                                label: { Label("局域网连接与只读查询", systemImage: "network") }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    GroupBox("自动化") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(key.automaticUnlock || key.automaticLock ? "阈值预览开启 · 无发送" : "阈值预览默认关闭")
                                .font(.headline)
                            Text(key.automationStatus).font(.caption).foregroundStyle(.secondary)
                            if key.automaticUnlock || key.automaticLock {
                                Button("关闭阈值预览", role: .destructive, action: key.stopAutomation)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("本版本提供明确目标绑定的 DK / Legacy 单次手动会话与只读发现，自动化仅阈值预览。实车兼容性待验证；Legacy/KA 已接入但尚待实车验收。")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding()
            }.navigationTitle("概览")
        }
    }

    private func metric(_ title: String, value: JSONValue?, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value.map { $0.display + ($0.number == nil ? "" : " " + unit) } ?? "—")
                .font(.headline).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
struct VehicleKeyView: View {
    @ObservedObject var model: VehicleKeyModel
    @State private var importing = false
    @State private var confirmingCommand: VehicleKeyCommand?
    @State private var confirmRemoval = false
    @State private var importingTarget = false
    @State private var confirmPhysicalReview = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(model.authenticated ? "当前会话已认证" : "尚未建立认证会话", systemImage: model.authenticated ? "checkmark.shield.fill" : "key")
                        .foregroundStyle(model.authenticated ? Color.green : Color.primary)
                    Text(model.status).font(.footnote)
                    Text(model.vehicleStatusText).font(.footnote).foregroundStyle(.secondary)
                    if let barrier = model.diagnosticBarrierText { Text(barrier).font(.footnote).foregroundStyle(.orange) }
                    if !model.message.isEmpty {
                        Text(model.message).font(.footnote).foregroundStyle(.orange).textSelection(.enabled)
                        Button("收起提示", action: model.clearMessage).font(.caption)
                    }
                } header: { Text("连接状态") }

                Section {
                    HStack {
                        Button(model.scanning ? "扫描中…" : "扫描 15 秒", action: model.startScan)
                            .buttonStyle(.borderedProminent).disabled(!model.canScan)
                        Button("停止扫描", action: model.stopScan)
                            .buttonStyle(.bordered).disabled(!model.scanning)
                    }
                    if model.devices.isEmpty { Text("点击扫描后手动选择设备；名称或广播 UUID 仅作线索。") .font(.footnote).foregroundStyle(.secondary) }
                    ForEach(model.devices) { device in
                        Button { model.select(device) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Image(systemName: device.id == model.selectedIdentifier ? "checkmark.circle.fill" : "circle")
                                    Text(device.name).font(.headline)
                                    Spacer()
                                    Text(device.rssi.map { "\($0) dBm" } ?? "RSSI 未提供").font(.caption)
                                }
                                Text(device.id).font(.caption2.monospaced()).textSelection(.enabled)
                                if device.configuredServiceAdvertised { Text("广播出现已配置的目标服务；仅为线索，尚未验证") .font(.caption).foregroundStyle(.secondary) }
                                if !device.advertisedServices.isEmpty {
                                    Text(device.advertisedServices.joined(separator: "\n")).font(.caption2).foregroundStyle(.secondary)
                                }
                                if device.hasGATT { Text(device.gattComplete ? "已有完整 GATT 回调" : "已有部分 GATT 清单").font(.caption).foregroundStyle(.secondary) }
                            }.foregroundStyle(.primary)
                        }.disabled(model.blockedByDiagnostics || model.authenticated || (model.hasOutstandingOperations && !model.scanning))
                    }
                    if model.selectedIdentifier != nil {
                        Button("只读识别所选 GATT", action: model.inspectSelected).disabled(!model.canInspect)
                    }
                } header: { Text("1 · 发现与明确选择（最多 80 台）") } footer: {
                    Text("扫描不连接。只读识别仅发现服务 UUID 和特征属性，无钥匙读取、订阅、认证或写入。CoreBluetooth UUID 是本 App 标识，非 MAC 地址。")
                }

                Section {
                    Text(model.targetConfigurationStatus).font(.footnote).foregroundStyle(.orange)
                    Button { importingTarget = true; importing = true } label: { Label("导入当前设备的目标配置 JSON", systemImage: "slider.horizontal.3") }
                        .disabled(!model.canImport)
                    Button("生成当前设备的 Legacy 目标配置", action: model.configureLegacyTarget)
                        .disabled(!model.canImport)
                    Button("清除本次目标配置", role: .destructive, action: model.clearTargetConfiguration)
                        .disabled(model.hasOutstandingOperations)
                    Text("显式绑定 peripheralIdentifier、serviceUUID、writeUUID、notifyUUID、nextCounter 与协议规则。缺少参数保留未验证状态；不套用参考车型 UUID。Legacy 目标不设置 nextCounter，序号由本机持久事务记录。")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("2 · 目标配置（无默认车型参数）") } footer: {
                    Text("配置仅保留本次运行；规则需与支持的严格字节格式精确匹配，认证和控制均由您显式发起。导入不重置 counter 或未知结果。")
                }

                Section {
                    Text(model.bindingText).font(.footnote)
                    if let device = model.selectedDevice { LabeledContent("所选设备", value: device.name) }
                    Button { importingTarget = false; importing = true } label: { Label("导入并绑定钥匙 JSON", systemImage: "square.and.arrow.down") }
                        .disabled(!model.canImport)
                    if model.stagedOfficialMaterial?.family == .dk {
                        Text("已暂存云端 DK 材料：可在数字钥匙页填写 keyNumber 后绑定，或继续使用本地 JSON。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if model.stagedOfficialMaterial?.family == .legacy {
                        Text("已暂存云端 Legacy 材料：可在数字钥匙页绑定 11 位手机号 UID 与派生密码。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button("移除本应用钥匙", role: .destructive) { confirmRemoval = true }
                        .disabled(!model.hasKey)
                } header: { Text("3 · Keychain 绑定") } footer: {
                    Text("本地文件至多 4096 字节，仅包含 dkey 与 keyNumber。dkey 为严格 16 字节（32 位 ASCII）十六进制，keyNumber 为 0…255 整数。钥匙与所选 UUID 一同保存于本应用钥匙串；更改绑定前请先断开。")
                }

                Section {
                    Button("连接绑定设备并认证", action: model.connect)
                        .disabled(!(model.canAuthenticate || model.canAuthenticateLegacy))
                    Button("断开并撤销当前验证", action: model.disconnect)
                        .disabled(!model.hasOutstandingOperations && !model.authenticated)
                    Text(model.protocolSendEnabled ? "每次连接使用新随机数并重新认证；会话空闲最多 60 秒，每会话只接受一条手动指令，随后断开。" : "尚未就绪：请补齐明确目标规则、绑定钥匙与计数记录；参考 C codec 仅作离线比较。")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("4 · 显式认证") }

                Section {
                    let commands = VehicleKeyCommand.allCases
                    ForEach(0..<((commands.count + 2) / 3), id: \.self) { row in
                        HStack(spacing: 12) {
                            ForEach(0..<3, id: \.self) { column in
                                let index = row * 3 + column
                                if index < commands.count { commandButton(commands[index]) }
                                else { Color.clear.frame(maxWidth: .infinity) }
                            }
                        }
                    }
                    Text("每条指令先持久消费序号，再写入；匹配协议 ACK 仍需现场核对，不作为自动化放行条件。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let result = model.lastResult {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("\(result.command) · \(result.confirmed ? "协议正回包" : "结果未确认")", systemImage: result.confirmed ? "checkmark.circle" : "questionmark.circle")
                                .font(.subheadline.bold())
                            Text(result.message).font(.footnote)
                            Text(result.receivedAt, format: .dateTime).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } header: { Text("5 · 单次手动控制") } footer: {
                    Text("单会话仅一条指令，严格小于 8 秒内的匹配正回包记录为协议 ACK。机械与整车功能仍须实车验证；超时、断连或负回包保留未知结果，不自动重发。")
                }

                Section {
                    Text(model.journalStatus).font(.footnote)
                    if model.needsPhysicalReview {
                        Button("记录已完成本地现场核对") { confirmPhysicalReview = true }
                            .disabled(model.hasOutstandingOperations || model.blockedByDiagnostics)
                    }
                    Text("锁态 / 六门盖 / 静止状态：未验证。协议 ACK 仅代表回包，不证明指令执行或车辆当前状态。")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("本地事务与独立物理状态") }

                Section("所选 GATT 与事件") {
                    DisclosureGroup("GATT 清单（不含特征值）") {
                        Text(model.gattText).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    DisclosureGroup("本机脱敏事件（最多 100 条）") {
                        ForEach(Array(model.events.suffix(100).enumerated()), id: \.offset) { _, event in
                            Text(event).font(.caption2.monospaced()).textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("钥匙")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls): if let url = urls.first { if importingTarget { model.importTarget(from: url) } else { model.importKey(from: url) } }
                case .failure: break // Cancellation/file-provider failure never imports partial bytes.
                }
            }
            .alert(item: $confirmingCommand) { command in
                Alert(title: Text("发送\(command.title)？"),
                      message: Text("所选设备：\(model.selectedDevice?.name ?? "绑定设备")。此动作未经实车验证，请在车辆旁确认环境与实际结果；BLE 协议回包不提供物理状态。"),
                      primaryButton: .default(Text("发送一次")) { model.perform(command) },
                      secondaryButton: .cancel(Text("取消")))
            }
            .confirmationDialog("确认已在车辆旁核实实际门锁与环境？", isPresented: $confirmPhysicalReview, titleVisibility: .visible) {
                Button("记录本地现场核对", action: model.recordLocalPhysicalReview)
                Button("取消", role: .cancel) {}
            } message: { Text("此操作只记录您的核对，不测量门锁，不重发命令，也不重置 counter 或证明上次指令执行。") }
            .alert("移除本应用绑定钥匙？", isPresented: $confirmRemoval) {
                Button("移除", role: .destructive, action: model.removeKey)
                Button("取消", role: .cancel) {}
            } message: { Text("当前连接与自动化验证会撤销；只删除本应用的一条绑定钥匙记录。") }
        }
    }

    private func commandButton(_ command: VehicleKeyCommand) -> some View {
        Button { confirmingCommand = command } label: {
            VStack(spacing: 8) {
                Image(systemName: command.symbol).font(.system(size: 30))
                Text(command.title).font(.subheadline.bold())
            }.frame(maxWidth: .infinity).padding(.vertical, 12)
        }.buttonStyle(.bordered).disabled(!model.canControl)
    }
}

@MainActor
struct VehicleSettingsView: View {
    @ObservedObject var model: VehicleKeyModel
    @ObservedObject var diagnostics: BLEDiagnosticsManager
    let openDiagnostics: () -> Void
    @State private var near = -70.0
    @State private var far = -82.0
    @State private var beaconUUID = ""
    @State private var beaconMajor = ""
    @State private var beaconMinor = ""
    @State private var temporaryExitMinutes = 30

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("预览靠近解锁门槛（不发送）", isOn: Binding(get: { model.automaticUnlock }, set: { model.setAutomation(unlock: $0, lock: model.automaticLock) }))
                        .disabled(model.blockedByDiagnostics)
                    Toggle("预览离开锁车门槛（不发送）", isOn: Binding(get: { model.automaticLock }, set: { model.setAutomation(unlock: model.automaticUnlock, lock: $0) }))
                        .disabled(model.blockedByDiagnostics)
                    Text(model.automationStatus).font(.footnote).foregroundStyle(.secondary)
                    Button("关闭阈值预览", role: .destructive, action: model.stopAutomation)
                    if model.temporaryDepartureSuppressed {
                        LabeledContent("临时下车", value: model.temporaryExitStatus)
                        Button("提前结束临时下车（不重连）", action: model.resumeAfterTemporaryExit)
                    } else {
                        Stepper(value: $temporaryExitMinutes, in: 1...720) {
                            LabeledContent("临时下车时长", value: "\(temporaryExitMinutes) 分钟")
                        }
                        Button("开始临时下车") {
                            model.pauseForTemporaryExit(durationMinutes: temporaryExitMinutes)
                        }
                    }
                    Text("自动发送关闭：车辆静止、六门盖、真实锁态与命令关联尚未齐备。临时下车只抑制离开锁车预览，近场解锁预览及扫描、连接、手动控制保持可用。")
                        .font(.caption)
                } header: { Text("前台阈值预览 · 默认关闭") } footer: {
                    Text("只预览稳定靠近 1 秒与远离 5 秒的信号门槛，RSSI 超过 4 秒即过期，不生成或发送车辆指令。可在钥匙页显式扫描后查看所选设备信号。临时下车时长为 1–720 分钟；结束或到时后恢复此前的离开锁车预览偏好，不自动重连。")
                }
                Section {
                    LabeledContent("靠近阈值", value: "\(Int(near)) dBm")
                    Slider(value: $near, in: -110 ... -20, step: 1)
                    LabeledContent("远离阈值", value: "\(Int(far)) dBm")
                    Slider(value: $far, in: -110 ... -20, step: 1)
                    Text("当前 RSSI：\(model.signalRSSI.map { "\($0) dBm" } ?? "未采样")")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("保存阈值并关闭预览") { model.setThresholds(near: Int(near), far: Int(far)) }
                        .disabled(model.busy || model.blockedByDiagnostics)
                } header: { Text("RSSI 校准") } footer: {
                    Text("取值 −110…−20 dBm，靠近阈值至少比远离强 5 dB。阈值保存在本机；RSSI 随环境变化，不是距离或车门状态。")
                }
                Section {
                    TextField("真实 iBeacon UUID", text: $beaconUUID)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack {
                        TextField("major 0…65535", text: $beaconMajor).keyboardType(.numberPad)
                        TextField("minor 0…65535", text: $beaconMinor).keyboardType(.numberPad)
                    }
                    Button("配置并请求始终定位") { model.configureBeacon(uuid: beaconUUID, major: beaconMajor, minor: beaconMinor) }
                        .disabled(model.busy || model.blockedByDiagnostics)
                    Button("停用 iBeacon 附加门禁", action: model.disableBeacon).disabled(!model.beaconRequired)
                    Text(model.beaconStatus).font(.footnote).foregroundStyle(.secondary)
                } header: { Text("可选 iBeacon 附加条件") } footer: {
                    Text("仅在此处主动配置时请求定位。需真实匹配广播、始终定位授权、区域内及 10 秒内有效测距；它只是附加放行条件，不单独发送车辆命令，也不假定车辆自带 iBeacon。更改配置会关闭预览；持久事务记录保留。")
                }
                Section("通知与诊断") {
                    Button("请求本机结果通知", action: model.requestNotifications)
                    Button(action: openDiagnostics) { Label("高级只读 BLE 诊断 / JSON", systemImage: "antenna.radiowaves.left.and.right") }
                        .disabled(model.hasOutstandingOperations)
                    if model.hasOutstandingOperations { Text("请先在钥匙页断开并等待系统终止回调，再打开高级诊断。") .font(.caption).foregroundStyle(.secondary) }
                    if let cleanup = diagnostics.cleanupMessage { Text(cleanup).font(.caption).foregroundStyle(.secondary) }
                    ShareLink(item: model.diagnosticText) { Label("分享脱敏钥匙诊断文本", systemImage: "square.and.arrow.up") }
                    Text("钥匙诊断仅包含状态、阈值、GATT UUID/属性和脱敏事件；不导出钥匙、随机数、设备名称、完整设备标识或位置。高级 JSON 的范围与身份字段在其页面单独展示。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !model.message.isEmpty { Section("操作提示") { Text(model.message).font(.footnote).foregroundStyle(.orange) } }
                Section("关于") {
                    LabeledContent("版本", value: "\(DmAppInfo.version) · 测试集成")
                    Text("严格 Swift DK 核心和 Legacy/KA 核心均已接入单次手动会话；自动化仅阈值预览。Legacy/KA、Xcode、签名安装、真机 BLE 和实车兼容性待验证。")
                        .font(.footnote).foregroundStyle(.secondary)
                    NavigationLink("开源许可与来源") { VehicleKeyNoticesView() }
                }
            }.navigationTitle("设置")
                .onAppear { near = Double(model.nearRSSI); far = Double(model.farRSSI) }
                .onChange(of: model.nearRSSI) { near = Double($0) }
                .onChange(of: model.farRSSI) { far = Double($0) }
        }
    }
}

struct VehicleKeyNoticesView: View {
    private var text: String {
        guard let url = Bundle.main.url(forResource: "KeyThirdPartyNotices", withExtension: "txt"),
              let content = try? String(contentsOf: url, encoding: .utf8) else {
            return "核心参考 SongKey16、zyzo/byd-ios-app 与 PoorGrammerA/BydBleAutoLock；MIT 许可。完整文本见随源代码提供的许可文件。"
        }
        return content
    }
    var body: some View {
        ScrollView { Text(text).font(.footnote.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding() }
            .navigationTitle("开源许可").navigationBarTitleDisplayMode(.inline)
    }
}
