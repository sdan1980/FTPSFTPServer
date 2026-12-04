import SwiftUI
import AppKit
import CoreImage
import ServerCore

/// 原生二维码视图（P2-2：复用全局单例 CIContext + NSCache 缓存位图，避免 1Hz 界面刷新重复渲染）
public struct QRCodeImageView: View {
    private static let sharedContext = CIContext()
    private static let imageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 16
        return cache
    }()

    public let content: String
    public let size: CGFloat

    public init(content: String, size: CGFloat = 180) {
        self.content = content
        self.size = size
    }

    public var body: some View {
        if let nsImage = Self.cachedOrGenerateQRCode(from: content, targetSize: size) {
            Image(nsImage: nsImage)
                .interpolation(.none)
                .resizable()
                .frame(width: size, height: size)
                .background(Color.white)
                .cornerRadius(8)
        } else {
            Text(L10n.t("无法生成二维码", "Failed to generate QR code"))
                .foregroundColor(.secondary)
                .frame(width: size, height: size)
        }
    }

    private static func cachedOrGenerateQRCode(from string: String, targetSize: CGFloat) -> NSImage? {
        let cacheKey = "\(Int(targetSize))|\(string)" as NSString
        if let cached = imageCache.object(forKey: cacheKey) {
            return cached
        }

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

        guard let cgImage = sharedContext.createCGImage(transformed, from: transformed.extent) else {
            return nil
        }
        let img = NSImage(cgImage: cgImage, size: NSSize(width: targetSize, height: targetSize))
        imageCache.setObject(img, forKey: cacheKey)
        return img
    }
}
