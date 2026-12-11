import SwiftUI
import AVFoundation
import UIKit

@MainActor
struct HeadUnitPairingView: View {
    @ObservedObject var model: VehicleViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var json = ""
    @State private var candidate: HeadUnitPairing?
    @State private var importError = ""
    @State private var scannerPresented = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("在车机主动生成 vehiclebridge/pairing/1 二维码，扫码或粘贴同一 JSON。导入和保存只处理本机配置，返回后点击连接才访问 Broker。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack {
                        Button { scannerPresented = true } label: { Label("相机扫码", systemImage: "qrcode.viewfinder") }.buttonStyle(.borderedProminent)
                        Button("从剪贴板粘贴 JSON") {
                            json = UIPasteboard.general.string ?? ""
                            candidate = nil
                            validate()
                        }.buttonStyle(.bordered)
                    }
                    Text("JSON（UTF-8 最多 2900 字节；内容含连接密码）").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: Binding(get: { json }, set: { json = $0; candidate = nil; importError = "" })).font(.caption.monospaced()).frame(minHeight: 160)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.secondary.opacity(0.4)))
                    HStack {
                        Text("\(json.utf8.count) / 2900 字节").font(.caption).foregroundStyle(json.utf8.count > 2900 ? Color.red : Color.secondary)
                        Spacer()
                        Button("检查配对 JSON", action: validate).buttonStyle(.bordered)
                    }
                    if !importError.isEmpty { Text(importError).font(.footnote).foregroundStyle(.red).textSelection(.enabled) }
                    if let candidate {
                        HeadUnitPairingSummary(pairing: candidate)
                        Button("确认摘要并保存配对") {
                            if model.savePairing(candidate) { json = ""; self.candidate = nil; dismiss() }
                            else { importError = model.error }
                        }.buttonStyle(.borderedProminent)
                        Text("密码仅写入本机 Keychain；不显示在摘要中。相机权限受限、无摄像头或识别失败时，上方粘贴 JSON 是完整导入入口。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.padding()
            }
            .navigationTitle("配对车机")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { json = ""; dismiss() } } }
            .sheet(isPresented: $scannerPresented) {
                NavigationStack {
                    HeadUnitQRScanner { text in
                        scannerPresented = false
                        json = text
                        validate()
                    }
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle("扫描车机配对码")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回粘贴 JSON") { scannerPresented = false } } }
                }
            }
        }
    }
    private func validate() {
        do {
            candidate = try HeadUnitPairing.parse(json)
            importError = ""
        } catch { candidate = nil; importError = error.localizedDescription }
    }
}

struct HeadUnitPairingSummary: View {
    let pairing: HeadUnitPairing
    var body: some View {
        GroupBox("配对摘要 · 请核对后连接") {
            VStack(alignment: .leading, spacing: 7) {
                Text(pairing.displayName).font(.headline)
                Text("车辆 ID：\(pairing.vehicleId)")
                Text("车机入口：\(display(pairing.headUnitAddress))")
                Text("手机入口：\(display(pairing.phoneAddress))")
                Text("订阅车况：\(pairing.stateTopic)")
                Text("订阅回执：\(pairing.responseTopic)")
                Text("发布查询：\(pairing.commandTopic)")
                Text("用户名：\(pairing.username.isEmpty ? "未填写（匿名）" : pairing.username)")
                Text("密码：\(pairing.password.isEmpty ? "未填写" : "已提供 · 摘要隐藏 · Keychain 保存")")
                Text("两入口需指向同一 Broker 消息空间；应用按车机明确提供的手机入口连接，不猜测端口或路径。")
                    .foregroundStyle(.secondary)
            }.font(.caption).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
    }
    private func display(_ address: String) -> String { pairing.displayAddress(address) }
}

private struct HeadUnitQRScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    func makeUIViewController(context: Context) -> HeadUnitQRScannerController {
        let controller = HeadUnitQRScannerController()
        controller.onCode = onCode
        return controller
    }
    func updateUIViewController(_ uiViewController: HeadUnitQRScannerController, context: Context) {}
    static func dismantleUIViewController(_ controller: HeadUnitQRScannerController, coordinator: ()) { controller.stopCamera() }
}

/// Camera starts only while this explicitly opened sheet is visible. Capture work
/// stays on its serial queue; denied/restricted access leaves the JSON import usable.
private final class HeadUnitQRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    private let capture = AVCaptureSession()
    private let captureQueue = DispatchQueue(label: "vehiclebridge.headunit.qr.capture")
    private var preview: AVCaptureVideoPreviewLayer?
    private var configured = false // captureQueue only
    private var delivered = false // main queue only
    private var visible = false // main queue only
    private let lifecycleLock = NSLock()
    private var cameraGeneration = UUID() // protected by lifecycleLock
    private var desiredRunning = false // protected by lifecycleLock
    private let message = UILabel()
    private var observers: [NSObjectProtocol] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let layer = AVCaptureVideoPreviewLayer(session: capture)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        preview = layer
        message.text = "将车机配对二维码置于画面内。权限受限时，返回粘贴同一 JSON。"
        message.textColor = .white; message.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        message.font = .preferredFont(forTextStyle: .body); message.numberOfLines = 0; message.textAlignment = .center
        message.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(message)
        NSLayoutConstraint.activate([message.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16), message.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16), message.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24)])
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.stopCamera() })
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.visible, self.viewIfLoaded?.window != nil, !self.delivered else { return }; self.requestCamera()
        })
    }
    override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); visible = true; requestCamera() }
    override func viewWillDisappear(_ animated: Bool) { visible = false; stopCamera(); super.viewWillDisappear(animated) }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
        if preview?.connection?.isVideoOrientationSupported == true { preview?.connection?.videoOrientation = .portrait }
    }
    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        let session = capture
        captureQueue.async { if session.isRunning { session.stopRunning() } }
    }
    private func requestCamera() {
        guard visible, viewIfLoaded?.window != nil, UIApplication.shared.applicationState == .active, !delivered else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configureAndStart()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, self.visible, self.viewIfLoaded?.window != nil, UIApplication.shared.applicationState == .active, !self.delivered else { return }
                    if granted { self.configureAndStart() } else { self.showMessage("相机权限未开启。返回后可直接粘贴配对 JSON。") }
                }
            }
        case .denied, .restricted: showMessage("相机权限受限。返回后可直接粘贴配对 JSON；也可在系统设置中开启相机权限。")
        @unknown default: showMessage("当前相机状态不可用。返回后粘贴配对 JSON。")
        }
    }
    private func cameraRequested(_ identity: UUID) -> Bool {
        lifecycleLock.lock(); defer { lifecycleLock.unlock() }
        return desiredRunning && cameraGeneration == identity
    }
    private func configureAndStart() {
        guard visible, UIApplication.shared.applicationState == .active, !delivered else { return }
        let identity = UUID()
        lifecycleLock.lock(); cameraGeneration = identity; desiredRunning = true; lifecycleLock.unlock()
        captureQueue.async { [weak self] in
            guard let self, self.cameraRequested(identity) else { return }
            if !self.configured {
                guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device) else { self.showMessage("此设备未提供可用摄像头。返回后粘贴配对 JSON。"); return }
                self.capture.beginConfiguration()
                let output = AVCaptureMetadataOutput()
                guard self.capture.canAddInput(input), self.capture.canAddOutput(output) else { self.capture.commitConfiguration(); self.showMessage("相机初始化失败。返回后粘贴配对 JSON。"); return }
                self.capture.addInput(input); self.capture.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: .main)
                guard output.availableMetadataObjectTypes.contains(.qr) else { self.capture.commitConfiguration(); self.showMessage("此相机未提供二维码识别。返回后粘贴配对 JSON。"); return }
                output.metadataObjectTypes = [.qr]
                self.capture.commitConfiguration()
                self.configured = true
            }
            guard self.cameraRequested(identity) else { return }
            if !self.capture.isRunning { self.capture.startRunning() }
            if !self.cameraRequested(identity), self.capture.isRunning { self.capture.stopRunning() }
        }
    }
    func stopCamera() {
        lifecycleLock.lock(); desiredRunning = false; cameraGeneration = UUID(); lifecycleLock.unlock()
        let session = capture
        captureQueue.async { if session.isRunning { session.stopRunning() } }
    }
    private func showMessage(_ text: String) { DispatchQueue.main.async { [weak self] in self?.message.text = text } }
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard visible, UIApplication.shared.applicationState == .active, !delivered, let object = metadataObjects.compactMap({ $0 as? AVMetadataMachineReadableCodeObject }).first(where: { $0.type == .qr }), let text = object.stringValue else { return }
        delivered = true
        stopCamera()
        onCode?(text)
    }
}
