import SwiftUI
import UIKit
import Charts

extension View {
    @ViewBuilder
    func glassPanel(_ radius: CGFloat = 22) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
    }

    @ViewBuilder
    func glassPill() -> some View {
        let shape = Capsule()
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
    }

    /// 使用系统 ButtonStyle；iOS 26+ 用 Liquid Glass，旧系统用 bordered。
    @ViewBuilder
    func nativeGlassButtonStyle(prominent: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
    }
}

// MARK: - 小部件

struct Sparkline: View {
    var values: [Double]
    var color: Color
    var logScale: Bool = false

    private struct Point: Identifiable {
        let id: Int
        let value: Double
    }

    private var points: [Point] {
        values.suffix(40).map { $0.isFinite ? max(0, $0) : 0 }
            .enumerated()
            .map { Point(id: $0.offset, value: logScale ? log1p($0.element) : $0.element) }
    }

    private var upperBound: Double {
        let vals = points.map(\.value)
        guard !vals.isEmpty else { return 1 }
        if logScale {
            // 与旧图一致：用 75 分位当上限，偶发峰值不把常态波动压成直线。
            let sorted = vals.sorted()
            let idx = min(sorted.count - 1, Int(Double(max(0, sorted.count - 1)) * 0.75))
            return max(sorted[idx], log1p(8192))
        }
        return max(vals.max() ?? 1, 1)
    }

    var body: some View {
        Chart(points) { point in
            AreaMark(
                x: .value("Index", point.id),
                yStart: .value("Min", 0),
                yEnd: .value("Value", point.value)
            )
            .foregroundStyle(color.opacity(0.16))
            .interpolationMethod(.linear)

            LineMark(
                x: .value("Index", point.id),
                y: .value("Value", point.value)
            )
            .foregroundStyle(color)
            .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            .interpolationMethod(.linear)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartYScale(domain: 0...upperBound)
        .chartPlotStyle { plotArea in
            plotArea.clipped()
        }
        .allowsHitTesting(false)
    }
}

struct StatCard<Content: View>: View {
    var title: String
    var value: String
    var unit: String = ""
    var accent: Color
    var progress: Double? = nil
    @ViewBuilder var extra: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(T.dim)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(value)
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(T.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                    .frame(width: 48, alignment: .trailing)
                Text(unit)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(T.dim)
                    .lineLimit(1)
                    .frame(width: 28, alignment: .leading)
            }
            extra()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            ProgressView(value: min(max(progress ?? 0, 0), 1))
                .progressViewStyle(.linear)
                .tint(progress == nil ? T.surface1 : accent)
            .frame(height: 4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassPanel(22)
    }
}

struct MiniBar: View {
    var pct: Double
    var color: Color
    var body: some View {
        ProgressView(value: min(max(pct, 0), 1))
            .progressViewStyle(.linear)
            .tint(color)
        .frame(height: 4)
    }
}

struct Backdrop: View {
    var art: UIImage?
    var body: some View {
        ZStack {
            T.crust
            if let a = art {
                Color.clear
                    .overlay(
                        Image(uiImage: a)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: 70)
                    )
                    .clipped()
                    .opacity(0.32)
                    .overlay(T.crust.opacity(0.52))
            }
            RadialGradient(colors: [T.blue.opacity(0.18), .clear],
                           center: .topTrailing, startRadius: 20, endRadius: 620)
            RadialGradient(colors: [T.mauve.opacity(0.14), .clear],
                           center: .bottomLeading, startRadius: 20, endRadius: 560)
            RadialGradient(colors: [T.pink.opacity(0.06), .clear],
                           center: .bottomTrailing, startRadius: 20, endRadius: 520)
        }
        .ignoresSafeArea()
    }
}

struct LinkChip: View {
    @ObservedObject var store: PanelStore
    private var on: Bool { store.connected }

    var body: some View {
        Label {
            Text(store.linkLabel)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(T.text)
        } icon: {
            Circle().fill(on ? T.green : T.red).frame(width: 6, height: 6)
                .shadow(color: (on ? T.green : T.red).opacity(0.8), radius: 4)
        }
        .padding(.horizontal, 12)
        // 与系统 Liquid Glass 圆形设置按钮（42×42）保持等高并中心对齐。
        .frame(height: 42)
        .glassPill()
        .frame(height: 42)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("连接状态：\(store.linkLabel)")
        .accessibilityIdentifier("linkChip")
    }
}

struct SettingsButton: View {
    @ObservedObject var store: PanelStore

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            store.showConnSheet = true
        } label: {
            Label("打开设置", systemImage: "gearshape.fill")
                .labelStyle(.iconOnly)
                .font(.system(size: 13.5, weight: .semibold))
                .frame(width: 32, height: 32)
        }
        .nativeGlassButtonStyle()
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .tint(T.text)
        .accessibilityLabel("打开设置")
        .accessibilityIdentifier("settingsButton")
    }
}

extension View {
    /// 页面外边距：左右把刘海/圆角安全区算进去，避免横屏被摄像头挡住。
    func pagePadding(_ pad: CGFloat) -> some View {
        self.padding(.leading, pad + UI.insets.left)
            .padding(.trailing, pad + UI.insets.right)
            .padding(.top, pad + UI.insets.top)
            .padding(.bottom, pad)
    }
}
