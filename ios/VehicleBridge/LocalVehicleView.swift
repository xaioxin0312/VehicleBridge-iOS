import SwiftUI

@MainActor
struct LocalVehicleView: View {
    @ObservedObject var model: LocalVehicleModel
    let pairing: HeadUnitPairing?

    var body: some View {
        Form {
            Section {
                TextField("车机配对中的车辆 ID", text: $model.vehicleId)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("车机局域网 IP / 主机名", text: $model.headUnitHost)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                if let pairing {
                    Button("采用已保存配对的车辆 ID") { model.usePairing(pairing) }
                }
                Button("启动手机监听", action: model.start).buttonStyle(.borderedProminent)
                Button("停止局域网连接", action: model.stop).disabled(!model.running)
            } header: { Text("手机与车机 · 同一局域网") } footer: {
                Text("在车机端填写本机局域网 IP 并开启局域网链路。手机监听 TCP 5366 与 UDP 19321，车机主动连接手机，车机 UDP 端口为 19323。两端车辆 ID 需一致。")
            }
            Section("链路状态") {
                Label(model.status, systemImage: model.running ? "network" : "network.slash")
                LabeledContent("TCP 监听", value: model.tcpListening ? "已启动" : "未启动")
                LabeledContent("TCP 车机连接", value: model.tcpConnected ? "已连接" : "未连接")
                LabeledContent("UDP 监听", value: model.udpListening ? "已启动" : "未启动")
                if !model.error.isEmpty { Text(model.error).font(.footnote).foregroundStyle(.orange) }
            }
            Section {
                Button("查询车况", action: model.querySnapshot).disabled(!model.running || !model.udpListening)
                if let date = model.querySubmittedAt {
                    LabeledContent("最近本机 UDP 提交", value: date.formatted(date: .omitted, time: .standard))
                }
                if let date = model.receivedAt {
                    LabeledContent("最近有效接收", value: date.formatted(date: .numeric, time: .standard))
                    LabeledContent("传输通道", value: model.channel)
                }
                Text("有效状态 \(model.acceptedCount) · 忽略状态 \(model.rejectedCount)").font(.caption)
            } header: { Text("只读车况查询") } footer: {
                Text("发送精确车辆状态查询，车机重新采样。旧 UDP 查询没有 requestId；本机提交与随后收到车况分别记录，不据此断言该包对应某次请求。TCP 分包 ACK 也只表示数据传输。")
            }
            if let state = model.state {
                Section("局域网最近快照") { StateView(state: state) }
            }
            Section {
                Text("局域网监听限前台。进入后台后关闭，回到前台请手动启动；车机端可手动重连 TCP。按配置来源地址过滤，旧协议没有对端身份认证，请使用可信的本地网络。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle("局域网车机")
    }
}
