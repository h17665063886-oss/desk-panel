import SwiftUI
import UIKit

// MARK: - 连接设置（原生 Sheet）

struct ConnectionSettingsView: View {
    @ObservedObject var store: PanelStore
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var draftMode: ConnMode = .usb
    @State private var draftIP: String = ""
    @State private var draftToken: String = ""
    @State private var errorText: String = ""
    @State private var loaded = false
    @State private var deviceInfo: DeviceSnapshot?

    var body: some View {
        ZStack {
            T.crust.ignoresSafeArea()
            GeometryReader { geo in
                let landscape = geo.size.width > geo.size.height
                ScrollView {
                    VStack(alignment: .leading, spacing: landscape ? 12 : 16) {
                        header(landscape: landscape)
                        appearanceCard(landscape: landscape)

                        if landscape {
                            // 横屏使用双列布局，充分利用宽度并保留滚动兜底，避免内容被裁切。
                            HStack(alignment: .top, spacing: 16) {
                                VStack(alignment: .leading, spacing: 12) {
                                    statusCard
                                    methodCard
                                }
                                .frame(maxWidth: .infinity, alignment: .topLeading)

                                VStack(alignment: .leading, spacing: 12) {
                                    if !errorText.isEmpty { errorLabel }
                                    saveButton
                                    deviceCard
                                }
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                        } else {
                            statusCard
                            methodCard
                            if !errorText.isEmpty { errorLabel }
                            saveButton
                            deviceCard
                        }
                    }
                    .padding(.horizontal, landscape ? 28 : 20)
                    .padding(.vertical, landscape ? 14 : 20)
                    .frame(maxWidth: 960, alignment: .topLeading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .foregroundStyle(T.text)
        .onAppear {
            if !loaded {
                draftMode = store.connMode
                draftIP = store.lanIP
                draftToken = store.lanToken
                deviceInfo = DeviceIdentity.snapshot()
                loaded = true
            }
        }
    }

    private func header(landscape: Bool) -> some View {
        // 「完成」与标题首行顶部对齐，不再相对两行标题整体居中而显得下坠。
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("设置")
                    .font(.system(size: landscape ? 21 : 24, weight: .semibold))
                    .foregroundStyle(T.text)
                Text("配色主题与手机连接方式")
                    .font(.system(size: 12))
                    .foregroundStyle(T.dim)
            }
            Spacer(minLength: 8)
            Button("完成") { dismiss() }
                .nativeGlassButtonStyle()
                .controlSize(.small)
                .tint(T.blue)
                .padding(.top, 1)
        }
    }

    // 配色预设 + 自定义配色
    private func appearanceCard(landscape: Bool) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "paintpalette.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(T.blue)
                Text("配色主题")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(T.dim)
                Spacer(minLength: 8)
                Text(theme.activeName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(T.text)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(theme.presets) { preset in
                        presetTile(preset)
                    }
                    presetTile(ThemePreset(
                        id: ThemeManager.customID,
                        name: "自定义",
                        subtitle: "自选 8 色",
                        palette: theme.customPalette
                    ))
                }
                .padding(.vertical, 1)
            }

            if theme.presetID == ThemeManager.customID {
                customThemeEditor(landscape: landscape)
            } else {
                Text("点选配色立即生效；选择「自定义」可逐项指定颜色。")
                    .font(.system(size: 11))
                    .foregroundStyle(T.faint)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(20)
    }

    private func presetTile(_ preset: ThemePreset) -> some View {
        let selected = theme.presetID == preset.id
        let palette = preset.palette
        return Button {
            theme.selectPreset(preset.id)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color(themeHex: palette.background))
                        .frame(width: 24, height: 24)
                        .overlay(Circle().stroke(T.text.opacity(0.22), lineWidth: 1))
                    Circle()
                        .fill(Color(themeHex: palette.accent))
                        .frame(width: 15, height: 15)
                    Circle()
                        .fill(Color(themeHex: palette.secondary))
                        .frame(width: 15, height: 15)
                }
                HStack(spacing: 4) {
                    Text(preset.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(T.text)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(T.blue)
                    }
                }
                Text(preset.subtitle)
                    .font(.system(size: 8.5))
                    .foregroundStyle(T.faint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 9)
            .frame(width: 88, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(selected ? T.surface0.opacity(0.9) : T.surface0.opacity(0.45))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(selected ? T.blue.opacity(0.9) : T.surface1.opacity(0.7),
                            lineWidth: selected ? 1.3 : 0.8)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("配色预设：\(preset.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func customThemeEditor(landscape: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text("逐项调色")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(T.text)
                Text("修改后立即保存并生效")
                    .font(.system(size: 10.5))
                    .foregroundStyle(T.faint)
                Spacer(minLength: 8)
                Menu {
                    ForEach(theme.presets) { preset in
                        Button("载入「\(preset.name)」为起点") {
                            theme.loadPresetIntoCustom(preset)
                        }
                    }
                } label: {
                    Label("载入预设", systemImage: "square.and.arrow.down")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(T.blue)
            }

            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: 8),
                    count: landscape ? 4 : 2
                ),
                spacing: 8
            ) {
                ForEach(ThemeColorRole.allCases) { role in
                    colorRoleRow(role)
                }
            }
        }
        .padding(.top, 2)
    }

    private func colorRoleRow(_ role: ThemeColorRole) -> some View {
        let hex = theme.customPalette[keyPath: role.keyPath]
        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                Text(role.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(T.text)
                Text(hex)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(T.faint)
            }
            Spacer(minLength: 2)
            ColorPicker("", selection: colorBinding(role), supportsOpacity: false)
                .labelsHidden()
                .scaleEffect(0.86)
                .frame(width: 32, height: 30)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(T.surface0.opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(T.surface1.opacity(0.7), lineWidth: 0.8)
        )
    }

    private func colorBinding(_ role: ThemeColorRole) -> Binding<Color> {
        Binding(
            get: { Color(themeHex: theme.customPalette[keyPath: role.keyPath]) },
            set: { newColor in
                if let hex = Color.themeHex(from: newColor) {
                    theme.setCustomColor(role, hex: hex)
                }
            }
        )
    }

    // 当前模式 / 连接状态
    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(store.connected ? T.green : T.red)
                    .frame(width: 8, height: 8)
                    .shadow(color: (store.connected ? T.green : T.red).opacity(0.8), radius: 4)
                Text("当前：\(store.connMode.title) · \(store.connected ? "在线" : "未连接")")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(T.text)
                Spacer(minLength: 4)
            }
            Text(store.connMode == .lan
                 ? (store.lanIP.isEmpty ? "尚未填写 Mac IP" : "Mac \(store.lanIP):8787")
                 : "通过数据线同步文件（Documents/）")
                .font(.system(size: 12))
                .foregroundStyle(T.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(20)
    }

    // 选择连接方式
    private var methodCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("连接方式").font(.system(size: 12, weight: .medium)).foregroundStyle(T.dim)
            Picker("连接方式", selection: $draftMode) {
                Text("数据线").tag(ConnMode.usb)
                Text("同一网络").tag(ConnMode.lan)
            }
            .pickerStyle(.segmented)
            .onChange(of: draftMode) { _, _ in errorText = "" }

            if draftMode == .lan {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Mac IP 地址").font(.system(size: 11.5, weight: .medium)).foregroundStyle(T.dim)
                    TextField("例如 192.168.1.10", text: $draftIP)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.numbersAndPunctuation)
                        .font(.system(size: 16, design: .rounded))
                        .foregroundStyle(T.text)
                        .padding(.horizontal, 12).padding(.vertical, 11)
                        .background(T.surface0.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(T.surface1, lineWidth: 0.8))

                    Text("访问令牌（可选）").font(.system(size: 11.5, weight: .medium)).foregroundStyle(T.dim)
                    TextField("Mac 设置了 PANEL_TOKEN 时填写", text: $draftToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 15, design: .rounded))
                        .foregroundStyle(T.text)
                        .padding(.horizontal, 12).padding(.vertical, 11)
                        .background(T.surface0.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(T.surface1, lineWidth: 0.8))

                    if let lan = store.stats?.lanIp, !lan.isEmpty {
                        HStack(spacing: 8) {
                            Text("Mac 报告的局域网 IP：\(lan)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(T.dim)
                            Spacer(minLength: 6)
                            Button("填入") { draftIP = lan }
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(T.blue)
                                .buttonStyle(.plain)
                        }
                    }

                    Text("Mac 端需以 PANEL_BIND=0.0.0.0 启动；若设置了 PANEL_TOKEN，请把同一个令牌填在上面。手机与 Mac 要连同一个 Wi-Fi。")
                        .font(.system(size: 11))
                        .foregroundStyle(T.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            } else {
                Text("保持原有文件通道：Mac 的 usb-sync 通过数据线读写 App 的 Documents/ 目录。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(T.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .glassPanel(20)
    }

    private var errorLabel: some View {
        Text(errorText)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(T.red)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var saveButton: some View {
        Button {
            apply()
        } label: {
            Label("保存并应用", systemImage: "checkmark.circle.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(T.crust)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .nativeGlassButtonStyle(prominent: true)
        .tint(T.blue)
        .controlSize(.large)
    }

    // 本机信息
    private var deviceCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("本机").font(.system(size: 12, weight: .medium)).foregroundStyle(T.dim)
            if let d = deviceInfo {
                infoRow("型号", "iphone", "\(d.model) · \(d.identifier)")
                infoRow("系统", "gearshape.2", d.os)
                infoRow("名称", "tag", d.name)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(20)
    }

    private func infoRow(_ title: String, _ icon: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Label(title, systemImage: icon).font(.system(size: 12)).foregroundStyle(T.dim)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(T.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private func apply() {
        let ip = draftIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if draftMode == .lan {
            if ip.isEmpty { errorText = "请填写 Mac 的 IP 地址"; return }
            if PanelStore.lanBaseURL(ip) == nil { errorText = "IP 地址格式不正确"; return }
        }
        errorText = ""
        store.applyConnection(mode: draftMode, ip: ip, token: draftToken)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismiss()
    }
}
