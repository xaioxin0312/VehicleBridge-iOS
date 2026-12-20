import SwiftUI

// MARK: - 更多控制（复刻 activity_more_control.xml：空调/车窗/多媒体/自定义 四 tab）
@MainActor
struct DmMoreControlView: View {
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var local: LocalVehicleModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var changed = false
    @State private var temp = 24.0
    @State private var wind = 4
    @State private var mode = 0
    @State private var cycle = 1
    @State private var frontDefrost = false
    @State private var rearDefrost = false
    @State private var mainSeat = 0
    @State private var passengerSeat = 0
    @State private var windowStates = [-1, -1, -1, -1]
    @State private var themeSunroof = false
    @State private var themeSunshade = false
    @State private var volume = 15
    @State private var customCommands: [CustomHeadUnitCommand] = []
    @State private var newCommandName = ""
    @State private var newCommandText = ""
    @State private var editingCommandID: UUID?
    @State private var resultText = ""

    struct CustomHeadUnitCommand: Identifiable, Codable, Equatable {
        var id = UUID()
        var name: String
        var command: String
        init(id: UUID = UUID(), name: String, command: String) {
            self.id = id; self.name = name; self.command = command
        }
    }

    private let tabs = ["空调", "车窗", "多媒体", "自定义"]

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "更多控制", onBack: { dismiss() }) {
                AnyView(
                    Button(action: { refreshState() }) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 18)).foregroundColor(DmColor.textSecondary)
                            .frame(width: 44, height: 44)
                    }
                )
            }
            if changed {
                HStack {
                    Text("⚠ 有改动未生效").font(DmFont.caption()).foregroundColor(DmColor.warning)
                    Spacer()
                    Button("立即生效") { applyAc() }
                        .font(DmFont.caption(.bold)).foregroundColor(DmColor.textPrimary)
                }
                .padding(.horizontal, 14).frame(height: 44)
                .dmCard(padding: 0)
                .padding(.horizontal, 16).padding(.bottom, 8)
            }
            if !resultText.isEmpty {
                Text(resultText + (local.commandStatus.isEmpty ? "" : " · " + local.commandStatus))
                    .font(DmFont.micro()).foregroundColor(DmColor.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            if !local.udpListening {
                Text("局域网 UDP 未启动：请先在“车辆 → 车辆控制”打开局域网页填写车机地址并启动")
                    .font(DmFont.micro()).foregroundColor(DmColor.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            HStack(spacing: 4) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { idx, name in
                    Button { tab = idx } label: {
                        Text(name)
                            .font(DmFont.caption())
                            .foregroundColor(tab == idx ? DmColor.textPrimary : DmColor.textSecondary)
                            .frame(maxWidth: .infinity).frame(height: 36)
                            .background(tab == idx ? DmColor.surface : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                    }.buttonStyle(.plain)
                }
            }
            .padding(4).frame(height: 44)
            .background(DmColor.surfaceSunken)
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
            .padding(.horizontal, 16)
            if mqtt.state == nil {
                Text("车辆离线，仅可查看 · 最后上报 --")
                    .font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.top, 8)
            }

            ScrollView {
                Group {
                    switch tab {
                    case 0: acTab
                    case 1: windowTab
                    case 2: mediaTab
                    default: customTab
                    }
                }
                .padding(.top, 12).padding(.horizontal, 16).padding(.bottom, 24)
            }
        }
        .background(DmColor.bg)
        .navigationBarHidden(true)
        .task { loadCustomCommands() }
    }

    private var acTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                Text("温度").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                Text(String(format: "%.1f °C", temp)).font(.system(size: 42, weight: .bold)).foregroundColor(DmColor.textPrimary)
                Slider(value: $temp, in: 16...30, step: 0.5).tint(DmColor.accent)
                    .onChange(of: temp) { _ in changed = true }
                HStack {
                    Text("16 °C").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                    Spacer()
                    Text("30 °C").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                }
            }.padding(16).dmCard(padding: 0)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("风量").font(DmFont.body()).foregroundColor(DmColor.textSecondary)
                    Spacer()
                    Text("\(wind) / 7").font(DmFont.caption(.bold)).foregroundColor(DmColor.textPrimary)
                }
                HStack(spacing: 10) {
                    Button("-") { wind = max(1, wind - 1); changed = true }
                        .font(.system(size: 22)).foregroundColor(DmColor.textSecondary)
                        .frame(width: 44, height: 44).background(DmColor.surfaceSunken)
                        .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                    HStack(spacing: 5) {
                        ForEach(0..<7, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 3)
                                .fill(i < wind ? DmColor.accent : DmColor.surfaceSunken)
                                .frame(maxWidth: .infinity).frame(height: 8)
                        }
                    }
                    Button("+") { wind = min(7, wind + 1); changed = true }
                        .font(.system(size: 22)).foregroundColor(DmColor.textSecondary)
                        .frame(width: 44, height: 44).background(DmColor.surfaceSunken)
                        .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                }
            }.padding(16).dmCard(padding: 0)

            VStack(alignment: .leading, spacing: 14) {
                Text("模式").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                HStack(spacing: 4) {
                    ForEach(["制冷", "制热", "通风"], id: \.self) { title in
                        let idx = ["制冷", "制热", "通风"].firstIndex(of: title) ?? 0
                        Button(title) { mode = idx; changed = true }
                            .font(DmFont.body(.bold)).foregroundColor(mode == idx ? DmColor.textPrimary : DmColor.textSecondary)
                            .frame(maxWidth: .infinity).frame(height: 40)
                            .background(mode == idx ? DmColor.surface : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                    }
                }.padding(4).background(DmColor.surfaceSunken).clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                Text("循环").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                HStack(spacing: 4) {
                    ForEach(["内循环", "外循环"], id: \.self) { title in
                        let idx = ["内循环", "外循环"].firstIndex(of: title) ?? 0
                        Button(title) { cycle = idx; send(idx == 0 ? AndroidHeadUnitCommand.innerCycle : AndroidHeadUnitCommand.outerCycle) }
                            .font(DmFont.body(.bold)).foregroundColor(cycle == idx ? DmColor.textPrimary : DmColor.textSecondary)
                            .frame(maxWidth: .infinity).frame(height: 40)
                            .background(cycle == idx ? DmColor.surface : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                    }
                }.padding(4).background(DmColor.surfaceSunken).clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
            }.padding(16).dmCard(padding: 0)

            DmCardBox(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("除霜与座椅").font(DmFont.body()).foregroundColor(DmColor.textPrimary)
                    Toggle("前除霜", isOn: Binding(get: { frontDefrost }, set: { value in
                        frontDefrost = value; send(value ? AndroidHeadUnitCommand.frontDefrostOn : AndroidHeadUnitCommand.frontDefrostOff)
                    })).tint(DmColor.accent)
                    Toggle("后除霜", isOn: Binding(get: { rearDefrost }, set: { value in
                        rearDefrost = value; send(value ? AndroidHeadUnitCommand.rearDefrostOn : AndroidHeadUnitCommand.rearDefrostOff)
                    })).tint(DmColor.accent)
                    HStack {
                        Text("主驾座椅").font(DmFont.body()).foregroundColor(DmColor.textPrimary)
                        Spacer()
                        ForEach(["关闭座椅", "通风", "加热"], id: \.self) { label in
                            Button(label) { mainSeat = ["关闭座椅", "通风", "加热"].firstIndex(of: label) ?? 0; send(label == "通风" ? AndroidHeadUnitCommand.driverVent : (label == "加热" ? AndroidHeadUnitCommand.driverHeat : AndroidHeadUnitCommand.closeSeat)) }
                                .font(DmFont.micro()).foregroundColor(DmColor.textSecondary)
                        }
                    }
                    HStack {
                        Text("副驾座椅").font(DmFont.body()).foregroundColor(DmColor.textPrimary)
                        Spacer()
                        ForEach(["关闭座椅", "通风", "加热"], id: \.self) { label in
                            Button(label) { passengerSeat = ["关闭座椅", "通风", "加热"].firstIndex(of: label) ?? 0; send(label == "通风" ? AndroidHeadUnitCommand.passengerVent : (label == "加热" ? AndroidHeadUnitCommand.passengerHeat : AndroidHeadUnitCommand.closeSeat)) }
                                .font(DmFont.micro()).foregroundColor(DmColor.textSecondary)
                        }
                    }
                }
            }
            Text("当前空调：\(acNote) · 温度 \(tempNote) · 风量 \(windNote)")
                .font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            HStack(spacing: 10) {
                Button("立即生效") { applyAc() }.buttonStyle(DmPrimaryButtonStyle(height: 46))
                Button("关闭空调") { send("关闭空调") }.buttonStyle(DmSecondaryButtonStyle(height: 46))
            }
        }
    }
    private var windowTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            DmCardBox(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("车窗俯视图").font(DmFont.body()).foregroundColor(DmColor.textPrimary)
                    HStack(spacing: 8) {
                        VStack(spacing: 14) {
                            windowControl("左前", index: 0, open: "左前开", half: "左前半开", close: "左前关")
                            windowControl("左后", index: 2, open: "左后开", half: "左后半开", close: "左后关")
                        }
                        Image(systemName: "car.top.door.front.left.and.front.right.and.rear.left.and.rear.right.closed")
                            .resizable().scaledToFit().frame(width: 80, height: 150)
                            .foregroundColor(DmColor.textTertiary)
                        VStack(spacing: 14) {
                            windowControl("右前", index: 1, open: "右前开", half: "右前半开", close: "右前关")
                            windowControl("右后", index: 3, open: "右后开", half: "右后半开", close: "右后关")
                        }
                    }
                    HStack(spacing: 8) {
                        smallButton("一键全开") { send("一键开窗") }
                        smallButton("一键半开") { send("半开车窗") }
                        smallButton("一键全关") { send("一键关窗") }
                    }
                    HStack(spacing: 8) {
                        smallButton("前排通风") { send("前排通风") }
                        smallButton("后排通风") { send("后排通风") }
                        smallButton("对角通风") { send("对角通风") }
                    }
                    HStack {
                        Text("天窗").font(DmFont.body()).foregroundColor(DmColor.textPrimary)
                        Spacer()
                        Button("打开") { send("打开天窗") }.font(DmFont.caption())
                        Button("关闭") { send("关闭天窗") }.font(DmFont.caption())
                    }.frame(height: 44)
                    HStack {
                        Text("遮阳帘").font(DmFont.body()).foregroundColor(DmColor.textPrimary)
                        Spacer()
                        Button("打开") { send("开遮阳帘") }.font(DmFont.caption())
                        Button("关闭") { send("关遮阳帘") }.font(DmFont.caption())
                    }.frame(height: 44)
                }
            }
            Text("命令按 Android 原版格式通过局域网 UDP 提交（端口 19323）；提交不等于车机已执行。")
                .font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
        }
    }
    private func windowControl(_ title: String, index: Int, open: String, half: String, close: String) -> some View {
        VStack(spacing: 4) {
            Text(title).font(DmFont.caption()).foregroundColor(DmColor.textPrimary)
            HStack(spacing: 4) {
                Button("开") { windowStates[index] = 2; send(open) }.font(DmFont.micro())
                Button("半") { windowStates[index] = 1; send(half) }.font(DmFont.micro())
                Button("关") { windowStates[index] = 0; send(close) }.font(DmFont.micro())
            }
        }.frame(maxWidth: .infinity)
    }
    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(DmFont.micro())
            .frame(maxWidth: .infinity).frame(height: 36)
            .background(DmColor.surface).clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
            .overlay(RoundedRectangle(cornerRadius: DmRadius.sm).strokeBorder(DmColor.border, lineWidth: 0.75))
    }

    private var mediaTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            DmCardBox(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("多媒体").font(DmFont.body()).foregroundColor(DmColor.textPrimary)
                    HStack(spacing: 8) {
                        smallButton("上一曲") { send("上一曲") }
                        smallButton("播放暂停") { send("暂停播放") }
                        smallButton("下一曲") { send("下一曲") }
                    }
                    Text("音量 \(volume) / 30").font(DmFont.caption()).foregroundColor(DmColor.textSecondary)
                    Slider(value: Binding(get: { Double(volume) }, set: { volume = Int($0) }), in: 0...30, step: 1)
                        .tint(DmColor.accent)
                    Button("应用音量") { send("音量 \(volume)") }
                        .buttonStyle(DmSecondaryButtonStyle(height: 40))
                }
            }
            DmCardBox(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("屏控").font(DmFont.body()).foregroundColor(DmColor.textPrimary)
                    Text("作用于车机中控屏").font(DmFont.caption()).foregroundColor(DmColor.textTertiary)
                    HStack(spacing: 8) {
                        smallButton("上一页") { send("上一页") }
                        smallButton("截图") { send("截图") }
                        smallButton("下一页") { send("下一页") }
                    }
                }
            }
        }
    }

    private var customTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            DmCardBox(padding: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("自定义指令").font(DmFont.body()).foregroundColor(DmColor.textPrimary)
                        Spacer()
                        Text("\(customCommands.count) 项").font(DmFont.caption()).foregroundColor(DmColor.textTertiary)
                    }
                    if customCommands.isEmpty {
                        Text("把常用动作存成指令，一键执行").font(DmFont.caption()).foregroundColor(DmColor.textTertiary)
                    } else {
                        ForEach(customCommands) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name).font(DmFont.body()).foregroundColor(DmColor.textPrimary)
                                    Text(item.command).font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                                }
                                Spacer(minLength: 8)
                                Button("执行") { send(item.command) }
                                    .font(DmFont.caption(.bold)).foregroundColor(DmColor.accentText)
                                Menu {
                                    Button("编辑") { beginEditing(item) }
                                    Button("上移") { moveCustomCommand(item.id, by: -1) }
                                    Button("下移") { moveCustomCommand(item.id, by: 1) }
                                    Button("删除", role: .destructive) {
                                        customCommands.removeAll { $0.id == item.id }
                                        if editingCommandID == item.id { cancelCommandEditing() }
                                        saveCustomCommands()
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .font(.system(size: 18)).foregroundColor(DmColor.textSecondary)
                                }
                                .accessibilityLabel("管理指令 \(item.name)")
                            }.frame(minHeight: 48)
                        }
                    }
                }
            }
            DmCardBox(padding: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(editingCommandID == nil ? "新建指令" : "编辑指令")
                        .font(DmFont.body()).foregroundColor(DmColor.textPrimary)
                    TextField("名称，如：提前开空调", text: $newCommandName).textFieldStyle(.roundedBorder)
                    TextField("命令原文，如：打开天窗", text: $newCommandText).textFieldStyle(.roundedBorder)
                    Button(editingCommandID == nil ? "保存指令" : "保存修改") {
                        let name = newCommandName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cmd = newCommandText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty, !cmd.isEmpty else { resultText = "请填写名称和命令"; return }
                        if let editingCommandID,
                           let index = customCommands.firstIndex(where: { $0.id == editingCommandID }) {
                            customCommands[index].name = name
                            customCommands[index].command = cmd
                            resultText = "已更新自定义指令"
                        } else {
                            customCommands.append(.init(name: name, command: cmd))
                            resultText = "已保存自定义指令"
                        }
                        saveCustomCommands()
                        cancelCommandEditing()
                    }.buttonStyle(DmPrimaryButtonStyle(height: 40))
                    if editingCommandID != nil {
                        Button("取消编辑") { cancelCommandEditing() }
                            .buttonStyle(DmSecondaryButtonStyle(height: 38))
                    }
                }
            }
        }
    }

    private func beginEditing(_ item: CustomHeadUnitCommand) {
        editingCommandID = item.id
        newCommandName = item.name
        newCommandText = item.command
    }

    private func cancelCommandEditing() {
        editingCommandID = nil
        newCommandName = ""
        newCommandText = ""
    }

    private func moveCustomCommand(_ id: UUID, by offset: Int) {
        guard let index = customCommands.firstIndex(where: { $0.id == id }) else { return }
        let destination = index + offset
        guard customCommands.indices.contains(destination) else { return }
        let item = customCommands.remove(at: index)
        customCommands.insert(item, at: destination)
        saveCustomCommands()
    }

    private func refreshState() {
        if mqtt.canQuery { mqtt.querySnapshot() }
        if local.running { local.querySnapshot() }
        resultText = "已刷新车辆状态"
    }

    private func send(_ command: String) {
        if local.sendCommand(command) {
            resultText = "已提交局域网 UDP：\(command)"
        } else {
            resultText = local.error
        }
    }

    private func applyAc() {
        send(AndroidHeadUnitCommand.acSummary(temperature: temp, wind: wind, mode: mode))
        changed = false
    }

    private func saveCustomCommands() {
        if let data = try? JSONEncoder().encode(customCommands) {
            UserDefaults.standard.set(data, forKey: "dm.custom.headUnit.commands")
        }
    }
    private func loadCustomCommands() {
        if let data = UserDefaults.standard.data(forKey: "dm.custom.headUnit.commands"),
           let saved = try? JSONDecoder().decode([CustomHeadUnitCommand].self, from: data) {
            customCommands = saved
        }
    }

    private var acNote: String {
        guard let state = mqtt.state else { return "--" }
        let snap = DmVehicleSnapshot.from(state)
        switch snap.acPowerState {
        case 1: return "运行中"
        case 0: return "已关闭"
        default: return "--"
        }
    }
    private var tempNote: String {
        guard let state = mqtt.state else { return "--" }
        return DmFormat.value(DmVehicleSnapshot.from(state).acTempRaw, unit: " °C")
    }
    private var windNote: String {
        guard let state = mqtt.state else { return "--" }
        return DmFormat.value(DmVehicleSnapshot.from(state).acWindLevel, unit: " 档")
    }

    private func controlTile(_ title: String, icon: String, note: String) -> some View {
        Button { changed = true } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 20)).foregroundColor(DmColor.accent)
                    .frame(width: 36, height: 36).background(DmColor.accentSoft).clipShape(Circle())
                Text(title).font(DmFont.body()).foregroundColor(DmColor.textPrimary)
                Spacer()
                Text(note).font(DmFont.caption()).foregroundColor(DmColor.textTertiary)
            }
            .padding(16)
            .dmCard(padding: 0)
        }.buttonStyle(.plain)
    }
}

// MARK: - 数字钥匙（复刻 activity_carkey.xml + 接入真实 BLE 流程）
@MainActor
struct DmCarKeyView: View {
    @ObservedObject var key: VehicleKeyModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmCommand: VehicleKeyCommand?
    @State private var authorizing = false
    @State private var authProgress = ""
    @State private var authError: String?
    @State private var currentQR: OfficialQRCode?
    @State private var hasStoredSession = false
    @State private var silentRefreshActive = false
    @State private var authWarning: String?
    @State private var sessionPersistenceWarning = false
    @State private var authorizationTask: Task<Void, Never>?
    @State private var authorizationGeneration: UInt64 = 0
    @State private var sessionReadGeneration: UInt64 = 0
    @State private var keyNumber = ""

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "数字钥匙", onBack: { dismiss() }) {
                AnyView(
                    Button("引擎自检") {}
                        .font(DmFont.caption()).foregroundColor(DmColor.accentText)
                        .frame(height: 40).padding(.horizontal, 10)
                )
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    statusCard
                    authCard
                    bleCard
                    if !key.message.isEmpty {
                        Text(key.message).font(DmFont.caption()).foregroundColor(DmColor.warning)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
        }
        .background(DmColor.bg)
        .navigationBarHidden(true)
        .task { refreshStoredSessionState() }
        .onDisappear { cancelAuthorization() }
        .confirmationDialog("确认指令", isPresented: Binding(
            get: { confirmCommand != nil }, set: { if !$0 { confirmCommand = nil } }
        ), presenting: confirmCommand) { command in
            Button(command.title, role: .destructive) { key.perform(command); confirmCommand = nil }
            Button("取消", role: .cancel) { confirmCommand = nil }
        } message: { command in
            Text("将发送一次「\(command.title)」。此动作未经实车验证，请现场确认车辆周边环境与结果；协议回包不代表物理执行。")
        }
    }

    // 连接状态卡：真实蓝牙状态
    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(key.authenticated ? "当前会话已认证" : "尚未建立认证会话")
                    .font(DmFont.body(.bold))
                    .foregroundColor(key.authenticated ? DmColor.success : DmColor.textPrimary)
                Spacer()
                if let rssi = key.signalRSSI {
                    Text("\(rssi) dBm").font(DmFont.caption()).foregroundColor(DmColor.textTertiary)
                }
            }
            Text(key.status).font(DmFont.caption()).foregroundColor(DmColor.textSecondary)
            Text(key.vehicleStatusText).font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            if !key.journalStatus.isEmpty {
                Text(key.journalStatus).font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            }
        }
        .dmCard()
    }

    // 扫码授权卡：接入真实官方云授权流程
    private var authCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("扫码授权钥匙").font(.system(size: 16, weight: .bold)).foregroundColor(DmColor.textPrimary)
            Text("构建 2.4.1").font(.system(size: 9)).foregroundColor(DmColor.textDisabled)
            Text("生成二维码 → 厂家官方 App 扫码并确认 → 本机轮询授权结果 → 换取真实 dk / keyNo / VIN / 车机 MAC / 协议族。")
                .font(DmFont.micro()).foregroundColor(DmColor.textTertiary)

            let material = key.stagedOfficialMaterial
            Text(authStateText(material))
                .font(DmFont.caption())
                .foregroundColor(material == nil ? DmColor.textSecondary : DmColor.success)

            HStack(spacing: 8) {
                Button(authorizing && !silentRefreshActive ? "授权中…" : "扫码授权") { startAuthorize() }
                    .buttonStyle(DmPrimaryButtonStyle(height: 40))
                    .disabled(authorizing)
                Button(silentRefreshActive ? "刷新中…" : "静默刷新") { startSilentRefresh() }
                    .buttonStyle(DmSecondaryButtonStyle(height: 40))
                    .disabled(authorizing || !hasStoredSession)
            }
            Text(hasStoredSession ? "本机已托管云会话，可无需再次扫码刷新" : "本机暂无托管云会话，请先完成一次扫码授权")
                .font(DmFont.micro()).foregroundColor(hasStoredSession ? DmColor.success : DmColor.textTertiary)

            if let material, material.hasUsableMaterial {
                if material.family == .legacy {
                    Button("绑定 Legacy 凭据到所选设备") { key.bindStagedOfficialLegacy() }
                        .buttonStyle(DmSecondaryButtonStyle(height: 40))
                        .disabled(!key.canBindOfficialLegacy)
                    Text("使用云端下发的蓝牙密码与手机号 UID；需要先扫描并选择一个设备。Legacy 尚未实车验证。")
                        .font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                } else {
                    Text("DK 材料需绑定明确 keyNumber；绑定到所选本机设备后才允许写入。")
                        .font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                    TextField("keyNumber 0…255", text: $keyNumber)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                    Button("绑定 DK 材料到所选设备") { key.bindStagedOfficialDK(keyNumber: keyNumber) }
                        .buttonStyle(DmSecondaryButtonStyle(height: 40))
                        .disabled(!key.canBindOfficialDK)
                }
            }
            if authorizing {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.8)
                    Text(authProgress).font(DmFont.micro()).foregroundColor(DmColor.textSecondary)
                }
            }
            if let err = authError {
                Text(err).font(DmFont.micro()).foregroundColor(DmColor.warning)
            }
            if let warning = authWarning {
                Text(warning).font(DmFont.micro()).foregroundColor(DmColor.warning)
            }
            if let qr = currentQR {
                Text("请用「厂家官方 App」扫描下方二维码，并在手机上点「确认授权」")
                    .font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                DmQRCodeView(text: qr.text, size: 220)
                    .frame(maxWidth: .infinity)
                Text(qr.text)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(DmColor.textTertiary)
                    .lineLimit(3).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("授权结果由本机轮询获取，全程不经第三方服务器")
                    .font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            }
        }
        .dmCard()
    }

    private func authStateText(_ material: BleCredentialSet?) -> String {
        guard let material else { return "未授权" }
        return material.family == .dk ? "已取得 DK 材料" : "已取得 Legacy 材料"
    }

    private func refreshStoredSessionState() {
        sessionReadGeneration &+= 1
        let generation = sessionReadGeneration
        let authorizer = OfficialCloudAuthorizer(
            transport: OfficialURLSessionTransport(session: URLSession.shared))
        Task { @MainActor in
            let stored = await authorizer.hasStoredSession()
            guard generation == sessionReadGeneration else { return }
            hasStoredSession = stored
        }
    }

    private func beginAuthorization(silent: Bool) {
        guard !authorizing else { return }
        authorizing = true
        silentRefreshActive = silent
        authError = nil
        authWarning = nil
        sessionPersistenceWarning = false
        currentQR = nil
        authProgress = silent ? "正在使用托管会话刷新车辆材料…" : "正在创建授权二维码…"
        let authorizer = OfficialCloudAuthorizer(
            transport: OfficialURLSessionTransport(session: URLSession.shared))
        authorizationGeneration &+= 1
        let generation = authorizationGeneration
        authorizationTask = Task { @MainActor in
            var sink: AsyncStream<OfficialQRAuthEvent>.Continuation!
            let events = AsyncStream<OfficialQRAuthEvent> { sink = $0 }
            let continuation = sink!
            let producer = Task {
                let deliver: @Sendable (OfficialQRAuthEvent) -> Void = { continuation.yield($0) }
                if silent {
                    await authorizer.refreshSilently(onEvent: deliver)
                } else {
                    await authorizer.authorize(device: .current(), onEvent: deliver)
                }
                continuation.finish()
            }
            await withTaskCancellationHandler {
                for await event in events {
                    guard !Task.isCancelled, generation == authorizationGeneration else { break }
                    handle(event)
                }
                await producer.value
            } onCancel: {
                producer.cancel()
                continuation.finish()
            }
            guard generation == authorizationGeneration else { return }
            authorizationTask = nil
        }
    }

    private func cancelAuthorization() {
        authorizationGeneration &+= 1
        authorizationTask?.cancel()
        authorizationTask = nil
        authorizing = false
        silentRefreshActive = false
        currentQR = nil
    }

    private func startAuthorize() {
        beginAuthorization(silent: false)
    }

    private func startSilentRefresh() {
        beginAuthorization(silent: true)
    }

    private func handle(_ event: OfficialQRAuthEvent) {
        switch event {
        case .roundStarted(let r):
            authProgress = "第 \(r)/6 轮授权准备中…"
        case .qrReady(let qr):
            currentQR = qr
            authProgress = "等待官方 App 扫码确认（二维码已生成）"
        case .status(let round, let code, let channel, let keys):
            var line = "第 \(round) 轮等待确认 codeStatus=\(code ?? "-") appChannel=\(channel ?? "空")"
            if !keys.isEmpty { line += " keys=[\(keys.joined(separator: ","))]" }
            authProgress = line
        case .tokenReady:
            currentQR = nil
            refreshStoredSessionState()
            authProgress = silentRefreshActive ? "已恢复托管云 Token，正在读取车辆信息…" : "已取得云 Token，正在读取车辆信息…"
        case .materialReady(let material):
            key.stageOfficialMaterial(material, authorizationID: material.authorizationID)
            authError = nil
            if !sessionPersistenceWarning { authWarning = nil }
            authProgress = silentRefreshActive ? "静默刷新成功，已更新蓝牙材料" : "授权成功，已取得蓝牙材料"
            authorizing = false
            silentRefreshActive = false
            refreshStoredSessionState()
        case .materialUnavailable(let report):
            let reason = report.issues.first.map { "\($0.stage) / \($0.category)" } ?? "未返回蓝牙材料"
            authError = "已授权但未取得蓝牙材料：\(reason)"
            if !sessionPersistenceWarning { authWarning = nil }
            authorizing = false
            silentRefreshActive = false
            refreshStoredSessionState()
        case .issue(let issue):
            let superseded = issue.isCloudSessionSuperseded || issue.category == "cloudSessionSuperseded"
            let terminal = superseded
                || issue.category == "authorizationExpired"
                || issue.category == "noStoredSession"
                || issue.category == "authorizationBusy"
                || issue.stage == "session"
                || issue.stage == "loadSession"
                || issue.stage == "silentRefresh"
            if terminal {
                if superseded {
                    authError = "云端已在其他手表设备登录，本机会话已失效。请重新扫码授权。"
                } else {
                    authError = "授权失败：\(issue.stage) / \(issue.category)"
                }
                if !sessionPersistenceWarning { authWarning = nil }
                currentQR = nil
                authorizing = false
                silentRefreshActive = false
            } else if issue.stage == "persistSession" {
                sessionPersistenceWarning = true
                authWarning = "云会话保存未成功，下次可能需要重新扫码。"
            } else if !sessionPersistenceWarning {
                authWarning = "正在继续尝试：\(issue.stage) / \(issue.category)"
            }
            refreshStoredSessionState()
        case .cancelled:
            authError = "授权已取消"
            if !sessionPersistenceWarning { authWarning = nil }
            currentQR = nil
            authorizing = false
            silentRefreshActive = false
            refreshStoredSessionState()
        }
    }

    // 蓝牙直控卡：接真实扫描/选择/认证/控制
    private var bleCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("蓝牙直控").font(.system(size: 15, weight: .bold)).foregroundColor(DmColor.textPrimary)

            HStack(spacing: 8) {
                Button(key.scanning ? "扫描中…" : "扫描设备") { key.startScan() }
                    .buttonStyle(DmSecondaryButtonStyle(height: 40))
                    .disabled(!key.canScan || key.scanning)
                Button("停止") { key.stopScan() }
                    .buttonStyle(DmSecondaryButtonStyle(height: 40))
                    .disabled(!key.scanning)
                Button("生成 Legacy 目标") { key.configureLegacyTarget() }
                    .buttonStyle(DmSecondaryButtonStyle(height: 40))
                    .disabled(!key.canImport)
            }

            // 扫描阶段提示：直接显示底层 status，便于判断卡在权限、电源还是扫描
            if !key.scanning {
                Text(key.status)
                    .font(DmFont.micro())
                    .foregroundColor(DmColor.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !key.canScan, !key.scanning {
                Text("当前不可扫描：请确认应用在前台，且高级诊断已关闭。")
                    .font(DmFont.micro()).foregroundColor(DmColor.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !key.devices.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("选择设备（只读识别）").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                    ForEach(key.devices) { device in
                        Button {
                            key.select(device)
                        } label: {
                            HStack {
                                Text(device.name).font(DmFont.caption())
                                    .foregroundColor(DmColor.textPrimary).lineLimit(1)
                                Spacer()
                                if key.selectedIdentifier == device.id {
                                    Image(systemName: "checkmark").foregroundColor(DmColor.accent)
                                }
                            }
                            .padding(.vertical, 8).padding(.horizontal, 10)
                            .background(key.selectedIdentifier == device.id ? DmColor.accentSoft : DmColor.surfaceSunken)
                            .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                        }.buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 8) {
                Button("连接并认证") { key.connect() }
                    .buttonStyle(DmSecondaryButtonStyle(height: 40))
                    .disabled(!(key.canAuthenticate || key.canAuthenticateLegacy))
                Button("断开") { key.disconnect() }
                    .buttonStyle(DmSecondaryButtonStyle(height: 40))
                    .disabled(key.selectedIdentifier == nil)
            }

            Divider().overlay(DmColor.divider)

            let commands = VehicleKeyCommand.allCases
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(commands) { command in
                    Button { confirmCommand = command } label: {
                        VStack(spacing: 5) {
                            Image(systemName: command.symbol).font(.system(size: 18))
                            Text(command.title).font(DmFont.micro())
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                        .background(DmColor.surfaceSunken)
                        .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(key.canControl ? DmColor.textPrimary : DmColor.textDisabled)
                    .disabled(!key.canControl)
                }
            }

            if key.needsPhysicalReview {
                Button("记录已完成本地现场核对") { key.recordLocalPhysicalReview() }
                    .buttonStyle(DmSecondaryButtonStyle(height: 40))
            }

            if let result = key.lastResult {
                Text("\(result.command)：\(result.confirmed ? "已收到协议正回包" : "结果未确认")")
                    .font(DmFont.micro())
                    .foregroundColor(result.confirmed ? DmColor.success : DmColor.warning)
                Text("协议回包不等于物理执行成功，请现场核实门锁。")
                    .font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            }
        }
        .dmCard()
    }
}
