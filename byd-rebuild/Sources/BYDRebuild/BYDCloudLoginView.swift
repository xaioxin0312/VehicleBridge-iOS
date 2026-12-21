import SwiftUI
import UIKit
import CoreImage.CIFilterBuiltins

@MainActor
final class BYDCloudLoginModel: ObservableObject {
    @Published var qrText = ""
    @Published var status = "准备扫码授权"
    @Published var isRunning = false
    @Published var isAuthorized = false
    @Published var issue = ""

    private let authorizer: OfficialCloudAuthorizer

    init() {
        authorizer = OfficialCloudAuthorizer(
            transport: OfficialURLSessionTransport(session: .shared)
        )
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        isAuthorized = false
        qrText = ""
        issue = ""
        status = "正在创建 BYD 授权二维码…"
        let authorizer = self.authorizer
        Task { @MainActor [weak self] in
            guard let self else { return }
            let device = OfficialCloudDevice.current()
            await authorizer.authorize(device: device) { event in
                Task { @MainActor [weak self] in
                    self?.consume(event)
                }
            }
            self.isRunning = false
        }
    }

    func cancel() {
        Task { await authorizer.cancelCurrentOperation() }
        isRunning = false
        status = "授权已停止"
    }

    func refreshStoredSession() {
        let authorizer = self.authorizer
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if let summary = try await authorizer.storedSessionSummary() {
                    isAuthorized = summary.canReadVehicleData || summary.canControl
                    status = isAuthorized ? "BYD 云会话已就绪" : "已找到会话，车辆资料未完成"
                } else {
                    isAuthorized = false
                    status = "尚未授权"
                }
            } catch {
                issue = "读取会话失败"
            }
        }
    }

    private func consume(_ event: OfficialQRAuthEvent) {
        switch event {
        case .roundStarted(let round):
            status = "授权轮次 \(round)/6，等待扫码…"
        case .qrReady(let qr):
            qrText = qr.text
            status = "请用 BYD App 扫描二维码"
        case .status(_, let rawCodeStatus, _, _):
            status = rawCodeStatus.map { "扫码状态：\($0)" } ?? "等待 BYD App 确认…"
        case .tokenReady:
            isAuthorized = true
            status = "账号授权成功，正在读取车辆资料…"
        case .materialReady:
            isAuthorized = true
            status = "授权完成，车辆云控已就绪"
            isRunning = false
        case .materialUnavailable:
            isAuthorized = true
            status = "账号已授权，但车辆附加资料未完成"
            isRunning = false
        case .issue(let eventIssue):
            issue = eventIssue.category
            status = "授权过程出现问题"
        case .cancelled:
            status = "授权已停止"
            isRunning = false
        }
    }
}

struct BYDCloudLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = BYDCloudLoginModel()

    var body: some View {
        ZStack {
            AppPalette.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    VStack(spacing: 12) {
                        Image(systemName: model.isAuthorized ? "checkmark.shield.fill" : "qrcode")
                            .font(.system(size: 42, weight: .semibold))
                            .foregroundStyle(model.isAuthorized ? AppPalette.green : AppPalette.blue)
                        Text(model.status)
                            .font(.system(size: 18, weight: .semibold))
                            .multilineTextAlignment(.center)
                        if !model.issue.isEmpty {
                            Text(model.issue)
                                .font(.system(size: 13))
                                .foregroundStyle(AppPalette.orange)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                    .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 22))

                    if !model.qrText.isEmpty && !model.isAuthorized {
                        BYDQRCodeView(payload: model.qrText)
                            .frame(width: 230, height: 230)
                            .padding(18)
                            .background(.white, in: RoundedRectangle(cornerRadius: 20))
                        Text("二维码由 BYD 云授权服务生成，授权完成后会自动保存本机云会话。")
                            .font(.system(size: 13))
                            .foregroundStyle(AppPalette.muted)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }

                    VStack(spacing: 12) {
                        Button {
                            model.start()
                        } label: {
                            Text(model.isRunning ? "授权进行中…" : "开始 BYD 扫码授权")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 15)
                                .background(AppPalette.blue, in: RoundedRectangle(cornerRadius: 18))
                        }
                        .disabled(model.isRunning)

                        Button {
                            model.refreshStoredSession()
                        } label: {
                            Text("读取已保存的云会话")
                                .font(.system(size: 16, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(AppPalette.cardRaised, in: RoundedRectangle(cornerRadius: 18))
                        }

                        if model.isRunning {
                            Button("停止授权") { model.cancel() }
                                .foregroundStyle(AppPalette.orange)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("授权后可用功能").font(.system(size: 16, weight: .semibold))
                        Text("门锁、后备箱、闪灯、寻车、车窗、远程空调、续航、油量、里程、车门状态和胎压。")
                        Text("座椅通风、座椅加热和方向盘加热不在当前官方云端动作表中，需要额外的车端协议。")
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(AppPalette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 18))
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 28)
            }
        }
        .safeAreaInset(edge: .top) {
            HStack {
                Button("关闭") { dismiss() }.foregroundStyle(AppPalette.blue)
                Spacer()
                Text("BYD 云授权").font(.system(size: 19, weight: .semibold))
                Spacer()
                Image(systemName: "lock.shield")
                    .foregroundStyle(model.isAuthorized ? AppPalette.green : AppPalette.muted)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(AppPalette.background)
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { model.refreshStoredSession() }
    }
}

struct BYDQRCodeView: View {
    let payload: String
    private let context = CIContext()

    var body: some View {
        if let image = makeImage() {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "qrcode")
                .resizable()
                .scaledToFit()
                .foregroundStyle(.black)
        }
    }

    private func makeImage() -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
