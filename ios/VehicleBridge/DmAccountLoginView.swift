import SwiftUI

/// Explicit CN account/password login screen. Credentials stay in the view state only:
/// nothing is persisted, and the login runs only when the user taps the button.
@MainActor
struct DmAccountLoginView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var password = ""
    @State private var status = ""
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("迪联管家账号密码登录")
                    .font(DmFont.h2(.bold)).foregroundColor(t.textPrimary)
                Text("按原安卓端 CN 登录链构造请求：/app/auth/login，Wbsk 白盒外层与强制导出的签名字段。登录只在本机界面进行一次，不保存账号密码，也不自动重试。账号密码登录完成后的车辆列表同步仍采用扫码链路的本地会话格式，需真机实测确认服务端兼容。")
                    .font(DmFont.caption()).foregroundColor(t.textSecondary)

                DmCardBox(padding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("账号/手机号", text: $username)
                            .textFieldStyle(.roundedBorder)
                            .textContentType(.username)
                            .disabled(busy)
                        SecureField("密码", text: $password)
                            .textFieldStyle(.roundedBorder)
                            .textContentType(.password)
                            .disabled(busy)
                        Button(busy ? "登录中…" : "登录") { Task { await login() } }
                            .buttonStyle(DmPrimaryButtonStyle(height: 44))
                            .disabled(busy || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                    }
                }
                if !status.isEmpty {
                    Text(status).font(DmFont.caption()).foregroundColor(t.textSecondary)
                        .textSelection(.enabled)
                }
                Text("登录响应仅在内存中展示 token 状态与 userId，不写入日志、Keychain 或诊断导出。登录成功不会自动绑定蓝牙钥匙，也不会自动发送车辆控制。")
                    .font(DmFont.micro()).foregroundColor(t.textTertiary)
            }
            .padding(16)
        }
        .background(t.bg)
        .navigationTitle("账号密码登录")
    }

    private func login() async {
        guard !busy else { return }
        busy = true
        status = "正在提交登录请求…"
        defer { busy = false }
        var config = BydLoginConfig(username: username.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
        config.device.imeiMd5 = "00000000000000000000000000000000"
        do {
            let client = BydAccountLoginClient(transport: OfficialURLSessionTransport(session: .shared))
            let response = try await client.login(config: config)
            status = "登录成功：userId \(response.userId)，signToken/encryToken 已取得（未持久化）。"
        } catch BydLoginError.business(let code) {
            status = "登录被拒绝：业务码 \(code)。"
        } catch {
            status = "登录未完成：\(error.localizedDescription)"
        }
    }
}
