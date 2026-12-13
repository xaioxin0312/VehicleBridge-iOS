import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

// MARK: - 二维码渲染（CoreImage）
enum DmQRCode {
    private static let context = CIContext()

    /// 把文本渲染为二维码 UIImage；失败返回 nil。
    static func image(from text: String, scale: CGFloat = 10) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// 二维码显示视图：白底黑码，带边框，直接可扫。
struct DmQRCodeView: View {
    @Environment(\.dm) private var t
    let text: String
    var size: CGFloat = 220

    var body: some View {
        Group {
            if let image = DmQRCode.image(from: text) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                Text("二维码渲染失败").font(DmFont.micro()).foregroundColor(t.warning)
                    .frame(width: size, height: size)
            }
        }
        .padding(12)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
    }
}
