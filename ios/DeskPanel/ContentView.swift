import SwiftUI
import UIKit

// MARK: - 根视图（原生竖向分页 + 右侧固定导航栏）

private struct PageNavItem: Identifiable {
    let id: Int
    let title: String
    let compactTitle: String
    let systemImage: String
}

struct ContentView: View {
    @StateObject private var store = PanelStore()
    // 配色变化时由 ThemeManager 驱动刷新；页面状态（currentPage 等）保持不动。
    @ObservedObject private var theme = ThemeManager.shared
    // 页面切换交给 ScrollView 的原生 paging：scrollPosition 写回 pageID，
    // 导航栏与页面读取同一个页码状态，不再手写拖拽手势。
    @State private var pageID: Int? = 0
    @State private var settledPage: Int = 0
    @State private var navOnRight = true
    @State private var detailMetric: MetricKind?
    @Namespace private var navGlassNS

    // 滚动途中 scrollPosition 可能短暂为 nil，保留上一次落定页码，
    // 导航栏高亮才不会闪回第一页。
    private var page: Int { pageID ?? settledPage }

    private static let navItems: [PageNavItem] = [
        PageNavItem(id: 0, title: "数据看板", compactTitle: "看板", systemImage: "square.grid.2x2.fill"),
        PageNavItem(id: 1, title: "正在播放", compactTitle: "播放", systemImage: "music.note"),
        PageNavItem(id: 2, title: "系统控制", compactTitle: "控制", systemImage: "slider.horizontal.3")
    ]

    /// 导航栏整体贴边；横屏时摄像头（刘海）在哪一侧，就把导航栏挪到另一侧。
    private func refreshNavSide() {
        let iface = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first?.interfaceOrientation
        // UIInterfaceOrientation.landscapeLeft 时刘海在屏幕右侧，导航栏换到左边
        navOnRight = (iface != .landscapeLeft)
    }

    var body: some View {
        Group {
            if ProcessInfo.processInfo.arguments.contains("--render") {
                DebugRender()
            } else {
                mainBody
            }
        }
        .sheet(isPresented: $store.showConnSheet) {
            ConnectionSettingsView(store: store)
                .preferredColorScheme(.dark)
        }
        .fullScreenCover(item: $detailMetric) { kind in
            MetricDetailPage(store: store, kind: kind) { detailMetric = nil }
        }
        .tint(T.blue)
        .foregroundStyle(T.text)
    }

    @ViewBuilder
    private func pageView(_ i: Int) -> some View {
        switch i {
        case 0: DashboardPage(store: store) { detailMetric = $0 }
        case 1: PlayerPage(store: store)
        default: ControlPage(store: store)
        }
    }

    @ViewBuilder
    private var mainBody: some View {
        ZStack {
            Backdrop(art: store.artwork)
                .id(theme.revision)

            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                ScrollView(.vertical) {
                    // 只有三页，使用普通 VStack（不延迟创建），避免 LazyVStack
                    // 懒加载估算高度时 scrollPosition 被吸回上一页。
                    VStack(spacing: 0) {
                        ForEach(0..<3, id: \.self) { i in
                            pageView(i)
                                .frame(width: w, height: h)
                                .scrollTransition(.interactive, axis: .vertical) { content, phase in
                                    let amount = min(abs(phase.value), 1)
                                    return content
                                        .scaleEffect(1 - 0.055 * amount)
                                        .opacity(1 - 0.45 * amount)
                                        .blur(radius: 2.0 * amount)
                                }
                                .id(i)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $pageID)
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: w, height: h)
                .ignoresSafeArea()
            }

            // 侧边居中的固定导航栏：始终位于屏幕右侧（随刘海方向避让），
            // 三页共用同一个页码状态，样式与交互参考 SwiftUI 原生 Liquid Glass 标签栏。
            navBar
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: navOnRight ? .trailing : .leading)
            .padding(.horizontal, 5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .clipped()
        .preferredColorScheme(.dark)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .onAppear {
            store.start()
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            refreshNavSide()
            for a in ProcessInfo.processInfo.arguments where a.hasPrefix("--page=") {
                if let v = Int(a.dropFirst(7)) {
                    let target = min(2, max(0, v))
                    pageID = target
                    settledPage = target
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--settings") {
                store.showConnSheet = true
            }
            for a in ProcessInfo.processInfo.arguments where a.hasPrefix("--detail=") {
                detailMetric = MetricKind(rawValue: String(a.dropFirst(9)))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { refreshNavSide() }
        }
        .onChange(of: pageID) { _, value in
            if let value = value { settledPage = value }
        }
        .background(GeometryReader { g in
            Color.clear
                .onAppear { DebugProbe.write(g.size) }
                .onChange(of: g.size) { _, s in DebugProbe.write(s) }
        })
    }

    private func goToPage(_ target: Int) {
        let clamped = min(2, max(0, target))
        guard clamped != page else { return }
        settledPage = clamped
        withAnimation(.snappy(duration: 0.32, extraBounce: 0.04)) {
            pageID = clamped
        }
    }

    /// 导航栏主体：iOS 26 下放进 GlassEffectContainer，让外框与选中玻璃块像原生标签栏一样融合。
    @ViewBuilder
    private var navBar: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 6) {
                navBarContent
            }
        } else {
            navBarContent
        }
    }

    private var navBarContent: some View {
        VStack(spacing: 3) {
            ForEach(Self.navItems) { item in
                let selected = page == item.id
                Button {
                    goToPage(item.id)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.systemImage)
                            .font(.system(size: 15, weight: .semibold))
                            .frame(height: 17)
                        Text(item.compactTitle)
                            .font(.system(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(selected ? T.blue : T.dim)
                    .frame(width: 42, height: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background {
                    if selected {
                        navSelectionGlass()
                    }
                }
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("navTab\(item.id)")
            }
        }
        .padding(4)
        .glassPanel(28)
        .animation(.snappy(duration: 0.30, extraBounce: 0.04), value: page)
        .sensoryFeedback(.selection, trigger: page)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pageNavigationBar")
    }

    /// 仿系统标签栏的滑动玻璃选中块：随页码在三个入口之间移动，并使用当前主题色高亮。
    @ViewBuilder
    private func navSelectionGlass() -> some View {
        let shape = Capsule(style: .continuous)
        if #available(iOS 26.0, *) {
            shape
                .fill(T.blue.opacity(0.12))
                .glassEffect(.regular.tint(T.blue.opacity(0.32)).interactive(), in: shape)
                .matchedGeometryEffect(id: "navSelectionGlass", in: navGlassNS)
        } else {
            shape
                .fill(T.blue.opacity(0.16))
                .overlay(shape.strokeBorder(T.blue.opacity(0.35), lineWidth: 1))
                .matchedGeometryEffect(id: "navSelectionGlass", in: navGlassNS)
        }
    }
}
