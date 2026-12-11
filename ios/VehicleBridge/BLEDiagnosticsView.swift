import SwiftUI
import UIKit

@MainActor
struct BLEDiagnosticsView: View {
    @ObservedObject var model: BLEDiagnosticsManager
    var onClose: (() -> Void)? = nil
    @State private var sharing: BLEShareFile?

    var body: some View {
        NavigationStack {
            List {
                Section("前台只读诊断") {
                    Text("首次点击扫描时，iOS 会询问蓝牙权限。这里只扫描周边 BLE 设备，并对手动选中的一台设备发现 GATT 结构；不请求定位权限。")
                        .font(.footnote)
                    Text("扫描最长 15 秒，连接最长 20 秒，结构发现最长 30 秒。进入后台或关闭此页会停止扫描并取消连接。此页打开期间钥匙 BLE 入口暂停。")
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button("扫描 15 秒", action: model.startScan)
                            .buttonStyle(.borderedProminent).disabled(!model.canStartScan)
                        Button("停止", action: model.stop)
                            .buttonStyle(.bordered).disabled(!model.isBusy)
                    }
                    Text(model.status).font(.footnote).accessibilityIdentifier("ble.status")
                    if let message = model.cleanupMessage {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("手动选择一台设备（最多 80 台）") {
                    if model.devices.isEmpty {
                        Text("暂无扫描结果。设备名称可能重复，请结合距离和 RSSI 手动选择。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(model.devices) { device in
                        Button {
                            model.diagnose(device)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(device.name).font(.headline)
                                    Spacer()
                                    Text(device.rssi.map { "\($0) dBm" } ?? "RSSI 未提供").font(.caption)
                                }
                                Text(device.id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                                Text(device.connectable == false ? "广播标记为不可连接" : "点击后仅连接并发现结构")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.foregroundStyle(.primary)
                        }.disabled(!model.canDiagnose(device))
                    }
                    Text("上方 UUID 是本 App 的 CoreBluetooth identifier，非 MAC 地址，也不是跨设备通用的车辆身份。扫描列表只在内存中展示，JSON 只导出下方明确标示的所选设备。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if let report = model.report {
                    selectedSection(report)
                    servicesSection(report)
                    candidatesSection(report)
                    issuesSection(report)
                    exportSection(report)
                }

                Section("诊断结果的含义") {
                    Text("仅列出服务、特征属性和描述符 UUID，不读取特征值或描述符值、不写入、不订阅，也不执行钥匙认证或车辆控制。")
                    Text("2021 宋 PLUS DM-i 的凭据获取和 Legacy/KA、dkey 分支仍待核实。GATT 形态候选不代表认证成功、数字钥匙已完成或车辆兼容性已验证。")
                    Text("此页仅在前台运行；回到前台后请手动发起下一轮。")
                }.font(.footnote)
            }
            .navigationTitle("BLE 诊断")
            .toolbar {
                if let onClose { ToolbarItem(placement: .cancellationAction) { Button("完成", action: onClose) } }
            }
            .sheet(item: $sharing) { file in
                BLEActivityView(url: file.url)
            }
        }
    }

    private func selectedSection(_ report: BLEDiagnosticReport) -> some View {
        Section("本轮所选设备") {
            Text(report.device.name).font(.headline)
            Text(report.device.coreBluetoothIdentifier).font(.caption.monospaced()).textSelection(.enabled)
            Text(report.device.identifierMeaning).font(.caption).foregroundStyle(.secondary)
            Text("扫描 RSSI：\(report.device.scanRSSI.map { "\($0) dBm" } ?? "未提供")")
            dateRow("RSSI 采样", report.device.scanObservedAt)
            dateRow("诊断开始", report.samplingStartedAt)
            if let end = report.samplingFinishedAt { dateRow("诊断结束", end) }
            Text("结果：\(outcomeName(report.outcome))").font(.footnote)
            if report.truncated { Text("部分结果达到数量上限，JSON 中已标记 truncated。 ").font(.caption).foregroundStyle(.orange) }
        }
    }

    private func servicesSection(_ report: BLEDiagnosticReport) -> some View {
        Section("GATT 结构（\(report.services.count) 个服务）") {
            if report.services.isEmpty { Text("尚未发现服务；连接失败或超时时仍可导出错误快照。").font(.footnote).foregroundStyle(.secondary) }
            ForEach(Array(report.services.enumerated()), id: \.offset) { _, service in
                DisclosureGroup {
                    Text("特征发现：\(service.characteristicDiscovery)").font(.caption)
                    ForEach(Array(service.characteristics.enumerated()), id: \.offset) { _, characteristic in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(characteristic.uuid).font(.caption.monospaced()).textSelection(.enabled)
                            Text("属性：\(characteristic.properties.isEmpty ? "未声明" : characteristic.properties.joined(separator: ", "))")
                                .font(.caption).foregroundStyle(.secondary)
                            Text("描述符发现：\(characteristic.descriptorDiscovery)").font(.caption)
                            ForEach(Array(characteristic.descriptors.enumerated()), id: \.offset) { _, descriptor in
                                Text("描述符 UUID：\(descriptor.uuid)").font(.caption.monospaced()).textSelection(.enabled)
                            }
                            if characteristic.descriptorDiscovery == "complete" && characteristic.descriptors.isEmpty {
                                Text("未发现描述符").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 4)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(service.uuid).font(.caption.monospaced())
                        Text("\(service.isPrimary ? "Primary" : "Secondary") · \(service.characteristics.count) 个特征")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func candidatesSection(_ report: BLEDiagnosticReport) -> some View {
        Section("仅结构形态候选") {
            if report.shapeCandidates.isEmpty {
                Text("尚无形态候选。未出现候选也不证明设备或协议不兼容。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(Array(report.shapeCandidates.enumerated()), id: \.offset) { _, candidate in
                VStack(alignment: .leading, spacing: 5) {
                    Text(candidate.label).font(.footnote.bold())
                    Text(candidate.serviceUUID).font(.caption.monospaced())
                    Text(candidate.evidence).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func issuesSection(_ report: BLEDiagnosticReport) -> some View {
        Section("本轮所选设备错误（\(report.errors.count)）") {
            if report.errors.isEmpty { Text("尚未记录错误。").font(.footnote).foregroundStyle(.secondary) }
            ForEach(Array(report.errors.enumerated()), id: \.offset) { _, issue in
                VStack(alignment: .leading, spacing: 4) {
                    Text(issue.message).font(.footnote)
                    Text("\(issue.stage) · \(issue.domain) · \(issue.code)").font(.caption.monospaced()).foregroundStyle(.secondary)
                    Text(issue.time, format: .dateTime).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func exportSection(_ report: BLEDiagnosticReport) -> some View {
        Section("所选设备 JSON") {
            Text("导出对象：\(report.device.name)").font(.footnote)
            Text("每次点击先冻结当前快照，再保存一个独立 JSON。内容仅含此设备的名称、App UUID、扫描 RSSI/时间、GATT 结构、属性和错误；不包含扫描列表、广播原始数据、MQTT 配置或钥匙。")
                .font(.caption).foregroundStyle(.secondary)
            Button(model.isExporting ? "正在保存…" : "保存当前快照为 JSON", action: model.exportSelected)
                .disabled(model.isExporting)
            if !model.exportMessage.isEmpty { Text(model.exportMessage).font(.caption).foregroundStyle(.secondary) }
            if let file = model.exportFile, file.diagnosticID == report.diagnosticID {
                dateRow("此文件导出时间", file.exportedAt)
                Button {
                    sharing = file
                } label: {
                    Label("分享已保存的 JSON", systemImage: "square.and.arrow.up")
                }
                Text("分享的是上述时间冻结的快照；后续诊断变化可再次保存。分享期间进入后台只会停止 BLE，已保存文件仍保留在 App 内。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func dateRow(_ label: String, _ date: Date) -> some View {
        HStack(alignment: .top) {
            Text(label)
            Spacer()
            Text(date, format: .dateTime).multilineTextAlignment(.trailing)
        }.font(.caption)
    }

    private func outcomeName(_ value: String) -> String {
        switch value {
        case "inProgress": return "进行中，导出将保存当前部分结果"
        case "completed": return "结构发现完成（未执行认证）"
        case "completedWithIssues": return "结构发现结束，有错误或截断"
        case "cancelledByUser": return "由用户停止"
        case "stoppedOnBackground": return "进入后台已停止"
        case "stoppedOnTabChange": return "离开此页已停止"
        case "connectionTimedOut": return "连接超时"
        case "discoveryTimedOut": return "结构发现超时"
        case "connectionFailed": return "连接失败"
        case "disconnected": return "连接中断"
        case "bluetoothUnavailable": return "蓝牙状态或权限未就绪"
        case "bluetoothReset": return "蓝牙已重置"
        case "peripheralUnavailable": return "设备引用已失效"
        case "previousSessionRetiring": return "上轮连接正在清理"
        case "serviceDiscoveryFailed": return "服务发现失败"
        case "servicesChanged": return "服务结构已变化"
        default: return value
        }
    }
}

private struct BLEActivityView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = controller.view
        controller.popoverPresentationController?.sourceRect = CGRect(x: 1, y: 1, width: 1, height: 1)
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
