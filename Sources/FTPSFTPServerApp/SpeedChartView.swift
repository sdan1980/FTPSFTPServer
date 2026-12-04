import SwiftUI
import ServerCore

/// Apple Activity Monitor 风格的 60 秒实时速率趋势图（纯 SwiftUI 绘制，兼容 macOS 11+）
public struct SpeedChartView: View {
    public let downloadSamples: [Double]
    public let uploadSamples: [Double]
    public let isRunning: Bool
    public let language: AppLanguage

    public init(
        downloadSamples: [Double],
        uploadSamples: [Double],
        isRunning: Bool = true,
        language: AppLanguage = L10n.effectiveLanguage
    ) {
        self.downloadSamples = downloadSamples
        self.uploadSamples = uploadSamples
        self.isRunning = isRunning
        self.language = language
    }

    public var body: some View {
        let _ = language
        let peak = max(
            downloadSamples.max() ?? 0,
            uploadSamples.max() ?? 0,
            1024.0
        )

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.accentColor)
                    Text(L10n.t("近 60 秒传输速率", "60-Second Throughput"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.primary)
                }

                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Circle().fill(Color.green).frame(width: 6, height: 6)
                        Text(L10n.t("下载", "Download"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    HStack(spacing: 4) {
                        Circle().fill(Color.purple).frame(width: 6, height: 6)
                        Text(L10n.t("上传", "Upload"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                if isRunning {
                    Text(L10n.t("峰值 \(ByteFormatting.formatSpeed(peak))", "Peak \(ByteFormatting.formatSpeed(peak))"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                } else {
                    Text(L10n.t("启动服务后开始采样", "Starts sampling when running"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            HStack(alignment: .center, spacing: 8) {
                GeometryReader { geo in
                    ZStack {
                        // 3 条精细参考网格线（顶部 / 中部 / 底部）
                        Path { path in
                            let h = geo.size.height
                            let w = geo.size.width
                            for frac in [CGFloat(0.15), CGFloat(0.5), CGFloat(0.85)] {
                                let y = h * frac
                                path.move(to: CGPoint(x: 0, y: y))
                                path.addLine(to: CGPoint(x: w, y: y))
                            }
                        }
                        .stroke(
                            Color(NSColor.separatorColor).opacity(0.45),
                            style: StrokeStyle(lineWidth: 0.75, dash: [3, 3])
                        )

                        if isRunning {
                            areaPath(samples: downloadSamples, maxValue: peak, size: geo.size)
                                .fill(
                                    LinearGradient(
                                        gradient: Gradient(colors: [Color.green.opacity(0.26), Color.green.opacity(0.01)]),
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                            linePath(samples: downloadSamples, maxValue: peak, size: geo.size)
                                .stroke(Color.green, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))

                            areaPath(samples: uploadSamples, maxValue: peak, size: geo.size)
                                .fill(
                                    LinearGradient(
                                        gradient: Gradient(colors: [Color.purple.opacity(0.22), Color.purple.opacity(0.01)]),
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                            linePath(samples: uploadSamples, maxValue: peak, size: geo.size)
                                .stroke(Color.purple, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                        } else {
                            Path { path in
                                let y = geo.size.height - 2
                                path.move(to: CGPoint(x: 0, y: y))
                                path.addLine(to: CGPoint(x: geo.size.width, y: y))
                            }
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        }
                    }
                }
                .frame(height: 76)

                // 右侧纵轴参考刻度
                VStack(alignment: .trailing) {
                    Text(isRunning ? ByteFormatting.formatSpeed(peak) : "–")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(isRunning ? ByteFormatting.formatSpeed(peak * 0.5) : "")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(Color.secondary.opacity(0.75))
                    Spacer()
                    Text("0")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(Color.secondary.opacity(0.75))
                }
                .frame(width: 62, height: 76)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(HIGTheme.cardBackground)
        .cornerRadius(HIGTheme.cardCornerRadius)
        .overlay(
            RoundedRectangle(cornerRadius: HIGTheme.cardCornerRadius)
                .stroke(HIGTheme.hairlineBorder, lineWidth: 0.75)
        )
    }

    private func linePath(samples: [Double], maxValue: Double, size: CGSize) -> Path {
        Path { path in
            guard samples.count >= 2 else { return }
            let stepX = size.width / CGFloat(samples.count - 1)
            for (idx, val) in samples.enumerated() {
                let x = CGFloat(idx) * stepX
                let ratio = CGFloat(min(max(val / maxValue, 0), 1))
                let y = size.height - ratio * (size.height - 8) - 4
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
                let y = size.height - ratio * (size.height - 8) - 4
                path.addLine(to: CGPoint(x: x, y: y))
            }
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.closeSubpath()
        }
    }
}
