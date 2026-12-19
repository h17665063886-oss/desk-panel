import SwiftUI
import UIKit

// MARK: - 第 4 页：应用

struct AppsPage: View {
    @ObservedObject var store: PanelStore
    @ObservedObject private var theme = ThemeManager.shared

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            let pad: CGFloat = landscape ? 22 : 20
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            LinkChip(store: store)
                            SettingsButton(store: store)
                        }
                        Text("应用").font(.system(size: 26, weight: .semibold)).foregroundStyle(T.text)
                        Text("点按启动").font(.system(size: 12)).foregroundStyle(T.dim)
                    }
                    Spacer()
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHGrid(rows: Array(repeating: GridItem(.fixed(landscape ? 76 : 86), spacing: 12),
                                          count: landscape ? 2 : 4),
                              spacing: 14) {
                        ForEach(store.apps) { app in
                            Button {
                                store.send(["t": "app", "bid": app.bid])
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                VStack(spacing: 6) {
                                    Group {
                                        if let img = store.icons[app.bid] {
                                            Image(uiImage: img).resizable().scaledToFit()
                                        } else {
                                            RoundedRectangle(cornerRadius: 12).fill(T.surface0.opacity(0.75))
                                                .overlay(Image(systemName: "app.dashed").foregroundStyle(T.faint))
                                        }
                                    }
                                    .frame(width: landscape ? 48 : 54, height: landscape ? 48 : 54)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                    Text(app.name)
                                        .font(.system(size: 10))
                                        .foregroundStyle(T.text.opacity(0.9))
                                        .lineLimit(1)
                                }
                                .frame(width: landscape ? 74 : 80, alignment: .top)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: .infinity, alignment: .top)

                Text("左右滑动看更多应用 · 上下滑动翻页 · 点按启动")
                    .font(.system(size: 10.5))
                    .foregroundStyle(T.faint)
                    .frame(maxWidth: .infinity)
            }
            .pagePadding(pad)
        }
    }
}

// MARK: - 常用应用选择器（最多 12 个）

struct QuickAppPicker: View {
    @ObservedObject var store: PanelStore
    var selected: [String]
    var onDone: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var picked: [String] = []

    private let maxCount = 12

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 5), spacing: 16) {
                        ForEach(store.apps) { app in
                            let on = picked.firstIndex(of: app.bid)
                            Button {
                                toggle(app.bid)
                            } label: {
                                VStack(spacing: 6) {
                                    ZStack(alignment: .topTrailing) {
                                        Group {
                                            if let img = store.icons[app.bid] {
                                                Image(uiImage: img).resizable().scaledToFit()
                                            } else {
                                                RoundedRectangle(cornerRadius: 12).fill(T.surface0.opacity(0.75))
                                                    .overlay(Image(systemName: "app.dashed").foregroundStyle(T.faint))
                                            }
                                        }
                                        .frame(width: 50, height: 50)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                        if let idx = on {
                                            Text("\(idx + 1)")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(T.crust)
                                                .frame(width: 17, height: 17)
                                                .background(Circle().fill(T.blue))
                                                .offset(x: 4, y: -4)
                                        } else if picked.count >= maxCount {
                                            RoundedRectangle(cornerRadius: 12)
                                                .fill(T.crust.opacity(0.6))
                                                .frame(width: 50, height: 50)
                                        }
                                    }
                                    Text(app.name)
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(T.subtext1)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .id(app.bid)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    Text("已选 \(picked.count)/\(maxCount) · 按点选顺序排在控制页")
                        .font(.system(size: 11.5))
                        .foregroundStyle(T.faint)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 2)
                        .padding(.bottom, 8)
                        .background(T.mantle.opacity(0.96))
                }
                .onAppear {
                    picked = selected
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        if let first = store.apps.first { proxy.scrollTo(first.bid, anchor: .top) }
                    }
                }
            }
            .background(T.crust.ignoresSafeArea())
            .navigationTitle("常用应用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(T.mantle, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(T.dim)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        onDone(picked)
                        dismiss()
                    }
                    .foregroundStyle(T.blue)
                }
            }
            .foregroundStyle(T.text)
        }
    }

    private func toggle(_ bid: String) {
        var next = picked
        if let i = next.firstIndex(of: bid) {
            next.remove(at: i)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } else if next.count < maxCount {
            next.append(bid)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return
        }
        picked = next
    }
}
