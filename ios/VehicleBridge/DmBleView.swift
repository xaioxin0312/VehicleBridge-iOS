import SwiftUI

// MARK: - 蓝牙页（1:1 复刻截图 2：总开关 / 未授权未采集 / 三列指标 / 启动停止采集 / 定位警告 / 走近解锁 / 离开锁车 / 参数设置 / 扫码授权）
@MainActor
struct DmBleView: View {
    @Environment(\.dm) private var t
    @ObservedObject var key: VehicleKeyModel
    @ObservedObject var ble: BLEDiagnosticsManager
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var local: LocalVehicleModel
    @State private var showCarKey = false
    @State private var showDiagnostics = false
    @State private var showTune = false
    @State private var showHud = false
    @State private var showQr = false
    @State private var temporaryExitMinutes = 30

    private var detecting: Bool { key.scanning }
    private var zoneText: String {
        guard let rssi = key.signalRSSI else { return "远场" }
        return rssi > key.nearRSSI ? "近场" : "远场"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("蓝牙钥匙").font(DmFont.h2(.bold)).foregroundColor(t.textPrimary)
                    Spacer()
                    Text("总开关").font(DmFont.caption()).foregroundColor(t.textTertiary)
                    Toggle("", isOn: Binding(
                        get: { key.bleMasterEnabled },
                        set: { key.setBleMasterEnabled($0) }))
                        .labelsHidden().tint(t.accent)
                }
                .frame(height: 56).padding(.horizontal, 16)

                ScrollView {
                    VStack(spacing: 10) {
                        statusCard
                        if key.bleMasterEnabled && !key.authenticated { locationWarning }
                        signalCard
                        autoActionsCard
                        temporaryExitCard
                        paramEntryCard
                        if !key.authenticated { authPromptCard }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 24)
                }
            }
            .background(t.bg).navigationBarHidden(true)
            .navigationDestination(isPresented: $showCarKey) { DmCarKeyView(key: key) }
            .navigationDestination(isPresented: $showDiagnostics) {
                BLEDiagnosticsView(model: ble, onClose: { showDiagnostics = false })
            }
            .navigationDestination(isPresented: $showTune) { DmBleTuneView(key: key) }
            .navigationDestination(isPresented: $showHud) {
                DmHudView(mqtt: mqtt, local: local)
            }
            .navigationDestination(isPresented: $showQr) { DmQrScanView() }
        }
    }

    // 状态卡：授权状态 + 采集来源 + 三列指标 + 启动/停止
    private var statusCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                DmChip(text: "限后台", fg: t.warning, bg: t.warningSoft)
                DmChip(text: key.motionPowerSavingEnabled ? "静止省电开" : "静止省电关")
                Spacer()
                Text("控制模式").font(DmFont.micro()).foregroundColor(t.textTertiary)
                DmChip(text: "仅云端", fg: t.textSecondary, bg: t.surfaceSunken)
                DmChip(text: "蓝牙优先", fg: t.accentText, bg: t.accentSoft)
            }

            HStack {
                Image(systemName: "key.fill")
                    .font(.system(size: 11)).foregroundColor(t.warning)
                Text("授信车辆：\(key.authenticated ? "已绑定" : "未授权")")
                    .font(DmFont.micro()).foregroundColor(t.textSecondary)
                Spacer()
                Button("蓝牙数据") { showDiagnostics = true }
                    .font(DmFont.caption(.bold)).foregroundColor(t.accentText)
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(t.keyBg).clipShape(Capsule())
            }

            HStack(spacing: 0) {
                metricColumn("连接通道", key.authenticated ? "已连接" : "待连接",
                             color: key.authenticated ? t.success : t.textPrimary)
                metricColumn("判定结果", zoneText, color: t.textPrimary)
                metricColumn("判定值", key.signalRSSI.map { "\($0) dBm" } ?? "-- dBm", color: t.textPrimary)
            }

            Text(!key.bleMasterEnabled ? "蓝牙钥匙总开关关闭 · 自动解锁/上锁与蓝牙直控已停用"
                 : (key.authenticated ? "钥匙 ✓ 授权 ✓ 解锁 ✓ 锁车 ✓ · 已采集"
                    : "钥匙 ✓ 授权 ✓ 解锁 × 锁车 × · 未采集"))
                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Button("启动采集") { key.startScan() }
                    .buttonStyle(DmPrimaryButtonStyle(height: 44))
                    .disabled(!key.canScan || detecting)
                Button("停止采集") { key.stopScan() }
                    .buttonStyle(DmSecondaryButtonStyle(height: 44))
                    .disabled(!detecting)
            }
        }
        .padding(14)
        .background(LinearGradient(colors: [t.cardTop, t.cardBottom], startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: DmRadius.lg).strokeBorder(t.border, lineWidth: 0.75))
    }

    private func metricColumn(_ title: String, _ value: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(title).font(DmFont.micro()).foregroundColor(t.textTertiary)
            Text(value).font(DmFont.body(.bold)).foregroundColor(color)
        }.frame(maxWidth: .infinity)
    }

    private var locationWarning: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("定位只允许了「仅在使用时」：锁屏或退到后台将收不到车机信号，自动解锁/离车锁车会失效。请改为「始终允许」")
                .font(DmFont.micro()).foregroundColor(t.warning)
            Button("去设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .font(DmFont.caption(.bold)).foregroundColor(t.textPrimary)
            .padding(.horizontal, 12).frame(height: 36)
            .background(t.btnTop)
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
            .overlay(RoundedRectangle(cornerRadius: DmRadius.sm).strokeBorder(t.border, lineWidth: 0.75))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(t.warningSoft)
        .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: DmRadius.lg).strokeBorder(t.warning.opacity(0.4), lineWidth: 0.75))
    }

    private var signalCard: some View {
        DmCardBox(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("蓝牙信号波形").font(DmFont.h3(.bold)).foregroundColor(t.textPrimary)
                    Spacer()
                    Text("缓冲 10:00 · 最多 1200 点").font(DmFont.micro()).foregroundColor(t.textTertiary)
                    DmChip(text: "RSSI", fg: t.textSecondary, bg: t.surfaceSunken)
                }
                rssiWaveformChart
                    .frame(height: 150)
                HStack(spacing: 10) {
                    legend("采样", t.accent); legend("进入", Color(hex: 0xff8a2a))
                    legend("离开", Color(hex: 0xbf4dff))
                    Spacer()
                    Text(key.signalRSSI.map { "\($0) dBm" } ?? "--")
                        .font(DmFont.caption(.bold)).foregroundColor(t.textPrimary)
                }
                HStack {
                    Text("离开 \(key.farRSSI) dBm").font(DmFont.caption()).foregroundColor(t.textSecondary)
                    Spacer()
                    Text("进入 \(key.nearRSSI) dBm").font(DmFont.caption()).foregroundColor(t.textSecondary)
                }
                Text(key.rssiWaveform.samples.isEmpty
                     ? "等待所选设备的广播或已认证连接 RSSI 样本。"
                     : "采样来自所选设备的广播与已认证连接；无效 RSSI 不绘入曲线。")
                    .font(DmFont.micro()).foregroundColor(t.textTertiary)
            }
        }
    }

    private var rssiWaveformChart: some View {
        let samples = key.rssiWaveform.samples
        let near = key.nearRSSI
        let far = key.farRSSI
        let accent = t.accent
        let nearColor = Color(hex: 0xff8a2a)
        let farColor = Color(hex: 0xbf4dff)
        let background = t.surfaceSunken
        return ZStack {
            RoundedRectangle(cornerRadius: DmRadius.md).fill(background)
            Canvas { context, size in
                let topValue = -20.0
                let bottomValue = -110.0
                func yPosition(_ rssi: Double) -> CGFloat {
                    let clamped = min(topValue, max(bottomValue, rssi))
                    return size.height * CGFloat((topValue - clamped) / (topValue - bottomValue))
                }
                for (value, color) in [(near, nearColor), (far, farColor)] {
                    var line = Path()
                    let y = yPosition(Double(value))
                    line.move(to: CGPoint(x: 0, y: y))
                    line.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(line, with: .color(color.opacity(0.85)), lineWidth: 1)
                }
                guard let last = samples.last else { return }
                let startTime = last.time - BleRSSIWaveform.maximumAge
                let span = max(1.0, BleRSSIWaveform.maximumAge)
                func xPosition(_ time: Double) -> CGFloat {
                    CGFloat(min(1.0, max(0.0, (time - startTime) / span))) * size.width
                }
                if samples.count == 1, let only = samples.first {
                    let point = CGPoint(x: xPosition(only.time), y: yPosition(Double(only.rssi)))
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 2, y: point.y - 2,
                                                        width: 4, height: 4)),
                                 with: .color(accent))
                } else {
                    var path = Path()
                    for (index, sample) in samples.enumerated() {
                        let point = CGPoint(x: xPosition(sample.time),
                                            y: yPosition(Double(sample.rssi)))
                        if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    context.stroke(path, with: .color(accent),
                                   style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
        }
    }
    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(color).frame(width: 10, height: 4)
            Text(title).font(DmFont.micro()).foregroundColor(t.textSecondary)
        }
    }

    private var autoActionsCard: some View {
        DmCardBox(padding: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "lock.open").font(.system(size: 16))
                        .foregroundColor(t.textSecondary).frame(width: 24)
                    Text("走近解锁").font(DmFont.body()).foregroundColor(t.textPrimary)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { key.automaticUnlock },
                        set: { key.setAutomation(unlock: $0, lock: key.automaticLock) }))
                        .labelsHidden().tint(t.accent)
                }.frame(minHeight: 56).padding(.horizontal, 14)
                Divider().overlay(t.divider).padding(.leading, 50)
                HStack(spacing: 12) {
                    Image(systemName: "lock").font(.system(size: 16))
                        .foregroundColor(t.textSecondary).frame(width: 24)
                    Text("离开锁车").font(DmFont.body()).foregroundColor(t.textPrimary)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { key.automaticLock },
                        set: { key.setAutomation(unlock: key.automaticUnlock, lock: $0) }))
                        .labelsHidden().tint(t.accent)
                }.frame(minHeight: 56).padding(.horizontal, 14)
                Divider().overlay(t.divider).padding(.leading, 50)
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("手机静止省电", isOn: Binding(
                        get: { key.motionPowerSavingEnabled },
                        set: { key.setMotionPowerSavingEnabled($0) }))
                        .font(DmFont.body()).tint(t.accent)
                    Text(key.motionPowerStatus)
                        .font(DmFont.micro()).foregroundColor(t.textSecondary)
                    Text("静止 2 分钟后每 2 秒采样；静止 10 分钟且自动化关闭时暂停 RSSI 采样。运动立即恢复，已认证 BLE 直连保持。")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
            }
        }
    }

    private var temporaryExitCard: some View {
        DmCardBox(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: key.temporaryDepartureSuppressed ? "car.side.lock" : "car.side")
                        .font(.system(size: 17)).foregroundColor(key.temporaryDepartureSuppressed ? t.warning : t.textSecondary)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("临时下车").font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                        Text(key.temporaryExitStatus)
                            .font(DmFont.micro())
                            .foregroundColor(key.temporaryDepartureSuppressed ? t.warning : t.textTertiary)
                    }
                    Spacer()
                    if key.temporaryDepartureSuppressed {
                        Text(temporaryCountdown)
                            .font(DmFont.caption(.bold)).monospacedDigit().foregroundColor(t.warning)
                    }
                }

                Text("仅暂时抑制离开锁车预览；扫描、连接、手动控制及走近解锁预览保持可用。到时恢复原离开锁车预览设置。")
                    .font(DmFont.micro()).foregroundColor(t.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !key.temporaryDepartureSuppressed {
                    Stepper(value: $temporaryExitMinutes, in: 1...720) {
                        HStack {
                            Text("抑制时长").font(DmFont.caption()).foregroundColor(t.textSecondary)
                            Spacer()
                            Text("\(temporaryExitMinutes) 分钟")
                                .font(DmFont.caption(.bold)).monospacedDigit().foregroundColor(t.textPrimary)
                        }
                    }
                    .tint(t.accent)
                }

                if key.temporaryDepartureSuppressed {
                    Button("提前结束临时下车") { key.resumeAfterTemporaryExit() }
                        .buttonStyle(DmSecondaryButtonStyle(height: 42))
                } else {
                    Button("开始临时下车") { key.pauseForTemporaryExit(durationMinutes: temporaryExitMinutes) }
                        .buttonStyle(DmPrimaryButtonStyle(height: 42))
                }
            }
        }
    }

    private var temporaryCountdown: String {
        let seconds = key.temporaryExitRemainingSeconds
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainder = seconds % 60
        return hours > 0
            ? String(format: "%02d:%02d:%02d", hours, minutes, remainder)
            : String(format: "%02d:%02d", minutes, remainder)
    }

    private var paramEntryCard: some View {
        Button { showTune = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "slider.horizontal.3").font(.system(size: 16))
                    .foregroundColor(t.textSecondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text("蓝牙参数设置").font(DmFont.body()).foregroundColor(t.textPrimary)
                    Text("波形调整 · 走近解锁 · 离开锁车 · 抑制")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(t.textTertiary)
            }
            .padding(14)
            .background(LinearGradient(colors: [t.cardTop, t.cardBottom], startPoint: .top, endPoint: .bottom))
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
            .overlay(RoundedRectangle(cornerRadius: DmRadius.lg).strokeBorder(t.border, lineWidth: 0.75))
        }.buttonStyle(.plain)
    }

    private var authPromptCard: some View {
        DmCardBox(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(key.authenticated ? "已授权 · 手填凭据" : "尚未授权 · 扫码后自动绑定车辆")
                    .font(DmFont.caption()).foregroundColor(t.textSecondary)
                Text("授信车辆：\(key.authenticated ? "已绑定" : "未授权")")
                    .font(DmFont.body()).foregroundColor(t.textPrimary)
                HStack(spacing: 8) {
                    Button("扫码授权钥匙") { showCarKey = true }
                        .buttonStyle(DmSecondaryButtonStyle(height: 44))
                    if key.authenticated {
                        Button("移除授权") { key.disconnect() }
                            .font(DmFont.body(.bold)).foregroundColor(t.danger)
                            .frame(height: 44)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
