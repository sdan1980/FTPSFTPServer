import SwiftUI
import AppKit
import CoreImage

public struct QRCodeImageView: View {
    public let content: String
    public let size: CGFloat

    public init(content: String, size: CGFloat = 180) {
        self.content = content
        self.size = size
    }

    public var body: some View {
        if let nsImage = generateQRCode(from: content, targetSize: size) {
            Image(nsImage: nsImage)
                .interpolation(.none)
                .resizable()
                .frame(width: size, height: size)
                .background(Color.white)
                .cornerRadius(8)
        } else {
            Text("无法生成二维码")
                .foregroundColor(.secondary)
                .frame(width: size, height: size)
        }
    }

    private func generateQRCode(from string: String, targetSize: CGFloat) -> NSImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")

        guard let outputImage = filter.outputImage else { return nil }
        let scaleX = targetSize / outputImage.extent.size.width
        let scaleY = targetSize / outputImage.extent.size.height
        let transformed = outputImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        let context = CIContext()
        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: targetSize, height: targetSize))
    }
}
