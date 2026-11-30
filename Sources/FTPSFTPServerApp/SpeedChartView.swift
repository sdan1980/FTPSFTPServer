import SwiftUI
import ServerCore

/// 纯 SwiftUI 绘制的 60 秒实时速率趋势图（兼容 macOS 11+，不依赖 macOS 13 Charts）
public struct SpeedChartView: View {
    public let downloadSamples: [Double]
    public let uploadSamples: [Double]

    public init(downloadSamples: [Double], uploadSamples: [Double]) {
        self.downloadSamples = downloadSamples
        self.uploadSamples = uploadSamples
    }

    public var body: some View {
        let peak = max(
            downloadSamples.max() ?? 0,
            uploadSamples.max() ?? 0,
            1024.0 // 最小刻度 1 KB/s，避免全 0 时除零
        )

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text("近 60 秒实时速率")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
                HStack(spacing: 4) {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text("下载").font(.system(size: 10)).foregroundColor(.secondary)
                }
                HStack(spacing: 4) {
                    Circle().fill(Color.purple).frame(width: 6, height: 6)
                    Text("上传").font(.system(size: 10)).foregroundColor(.secondary)
                }
                Spacer()
                Text("峰值 \(ByteFormatting.formatSpeed(peak))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            GeometryReader { geo in
                ZStack {
                    // 参考网格线
                    Path { path in
                        let midY = geo.size.height * 0.5
                        path.move(to: CGPoint(x: 0, y: midY))
                        path.addLine(to: CGPoint(x: geo.size.width, y: midY))
                    }
                    .stroke(Color.secondary.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

                    areaPath(samples: downloadSamples, maxValue: peak, size: geo.size)
                        .fill(
                            LinearGradient(
                                gradient: Gradient(colors: [Color.green.opacity(0.28), Color.green.opacity(0.02)]),
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    linePath(samples: downloadSamples, maxValue: peak, size: geo.size)
                        .stroke(Color.green, lineWidth: 1.5)

                    areaPath(samples: uploadSamples, maxValue: peak, size: geo.size)
                        .fill(
                            LinearGradient(
                                gradient: Gradient(colors: [Color.purple.opacity(0.25), Color.purple.opacity(0.02)]),
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    linePath(samples: uploadSamples, maxValue: peak, size: geo.size)
                        .stroke(Color.purple, lineWidth: 1.5)
                }
            }
            .frame(height: 46)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    private func linePath(samples: [Double], maxValue: Double, size: CGSize) -> Path {
        Path { path in
            guard samples.count >= 2 else { return }
            let stepX = size.width / CGFloat(samples.count - 1)
            for (idx, val) in samples.enumerated() {
                let x = CGFloat(idx) * stepX
                let ratio = CGFloat(min(max(val / maxValue, 0), 1))
                let y = size.height - ratio * (size.height - 4) - 2
                if idx == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
        }
    }

    private func areaPath(samples: [Double], maxValue: Double, size: CGSize) -> Path {
        Path { path in
            guard samples.count >= 2 else { return }
            let stepX = size.width / CGFloat(samples.count - 1)
            path.move(to: CGPoint(x: 0, y: size.height))
            for (idx, val) in samples.enumerated() {
                let x = CGFloat(idx) * stepX
                let ratio = CGFloat(min(max(val / maxValue, 0), 1))
                let y = size.height - ratio * (size.height - 4) - 2
                path.addLine(to: CGPoint(x: x, y: y))
            }
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.closeSubpath()
        }
    }
}
