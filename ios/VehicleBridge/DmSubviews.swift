import SwiftUI

// MARK: - 更多控制（复刻 activity_more_control.xml：空调/车窗/多媒体/自定义 四 tab）
@MainActor
struct DmMoreControlView: View {
    @ObservedObject var mqtt: VehicleViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var changed = false

    private let tabs = ["空调", "车窗", "多媒体", "自定义"]

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "更多控制", onBack: { dismiss() }) {
                AnyView(
                    Button(action: {}) {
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
                    Button("立即生效") { changed = false }
                        .font(DmFont.caption(.bold)).foregroundColor(DmColor.textPrimary)
                }
                .padding(.horizontal, 14).frame(height: 44)
                .dmCard(padding: 0)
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
    }

    private var acTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            controlTile("空调开关", icon: "power", note: acNote)
            controlTile("温度调节", icon: "thermometer", note: tempNote)
            controlTile("风量", icon: "fan", note: windNote)
        }
    }
    private var windowTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            controlTile("车窗透气", icon: "rectangle.on.rectangle.angled", note: "--")
            controlTile("天窗", icon: "rectangle.topthird.inset.filled", note: "--")
            controlTile("遮阳帘", icon: "curtains.closed", note: "--")
        }
    }
    private var mediaTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            controlTile("音量", icon: "speaker.wave.2", note: "--")
            controlTile("媒体控制", icon: "play.circle", note: "--")
        }
    }
    private var customTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("自定义控件").font(DmFont.body()).foregroundColor(DmColor.textSecondary)
            Text("在车机端配置自定义按钮后在此显示。").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
        }.frame(maxWidth: .infinity, alignment: .leading).dmCard()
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
        .confirmationDialog("确认指令", isPresented: .constant(confirmCommand != nil), presenting: confirmCommand) { command in
            Button(command.title, role: .destructive) { key.perform(command); confirmCommand = nil }
            Button("取消", role: .cancel) { confirmCommand = nil }
        } message: { command in
            Text("将发送一次「\(command.title)」。请现场核实物理门锁。")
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
                Button(authorizing ? "授权中…" : "扫码授权") { startAuthorize() }
                    .buttonStyle(DmPrimaryButtonStyle(height: 40))
                    .disabled(authorizing)
                Button("静默刷新") { startAuthorize() }
                    .buttonStyle(DmSecondaryButtonStyle(height: 40))
                    .disabled(authorizing)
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

    private func startAuthorize() {
        guard !authorizing else { return }
        authorizing = true
        authError = nil
        currentQR = nil
        authProgress = "正在创建授权二维码…"
        let authorizer = OfficialCloudAuthorizer(
            transport: OfficialURLSessionTransport(session: URLSession.shared))
        Task { @MainActor in
            await authorizer.authorize(device: .current()) { event in
                Task { @MainActor in handle(event) }
            }
        }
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
            authProgress = "已取得云 Token，正在读取车辆信息…"
        case .materialReady(let material):
            key.stageOfficialMaterial(material, authorizationID: material.authorizationID)
            authProgress = "授权成功，已取得蓝牙材料"
            authorizing = false
        case .materialUnavailable(let report):
            let reason = report.issues.first.map { "\($0.stage) / \($0.category)" } ?? "未返回蓝牙材料"
            authError = "已授权但未取得蓝牙材料：\(reason)"
            authorizing = false
        case .issue(let issue):
            authError = "授权失败：\(issue.stage) / \(issue.category)"
            if issue.category == "authorizationExpired" { authorizing = false }
        case .cancelled:
            authError = "授权已取消"
            authorizing = false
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
                    .disabled(!key.canAuthenticate)
                Button("断开") { key.disconnect() }
                    .buttonStyle(DmSecondaryButtonStyle(height: 40))
                    .disabled(key.selectedIdentifier == nil)
            }

            Divider().overlay(DmColor.divider)

            HStack(spacing: 8) {
                Button("解锁") { confirmCommand = .unlock }
                    .buttonStyle(DmPrimaryButtonStyle(height: 44))
                    .disabled(!key.canControl)
                Button("上锁") { confirmCommand = .lock }
                    .buttonStyle(DmPrimaryButtonStyle(height: 44))
                    .disabled(!key.canControl)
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
