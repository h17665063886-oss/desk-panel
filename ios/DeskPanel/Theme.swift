import SwiftUI
import UIKit
import Combine
import Foundation

// MARK: - 主题模型与持久化

/// 用户可自定义的 8 个主题角色。其余颜色由这 8 项按固定规则派生，保证整套界面一起变化。
enum ThemeColorRole: String, CaseIterable, Identifiable {
    case background, surface, text, accent, secondary, success, warning, danger

    var id: String { rawValue }

    var title: String {
        switch self {
        case .background: return "背景色"
        case .surface: return "卡片色"
        case .text: return "文字色"
        case .accent: return "主色"
        case .secondary: return "副色"
        case .success: return "成功色"
        case .warning: return "警告色"
        case .danger: return "危险色"
        }
    }

    var keyPath: WritableKeyPath<ThemePalette, String> {
        switch self {
        case .background: return \.background
        case .surface: return \.surface
        case .text: return \.text
        case .accent: return \.accent
        case .secondary: return \.secondary
        case .success: return \.success
        case .warning: return \.warning
        case .danger: return \.danger
        }
    }
}

struct ThemePalette: Codable, Equatable {
    var background: String
    var surface: String
    var text: String
    var accent: String
    var secondary: String
    var success: String
    var warning: String
    var danger: String

    static let mocha = ThemePalette(
        background: "#11111B", surface: "#1E1E2E", text: "#CDD6F4",
        accent: "#89B4FA", secondary: "#CBA6F7", success: "#A6E3A1",
        warning: "#FAB387", danger: "#F38BA8"
    )
    static let nord = ThemePalette(
        background: "#2E3440", surface: "#3B4252", text: "#ECEFF4",
        accent: "#88C0D0", secondary: "#B48EAD", success: "#A3BE8C",
        warning: "#EBCB8B", danger: "#BF616A"
    )
    static let rose = ThemePalette(
        background: "#191724", surface: "#1F1D2E", text: "#E0DEF4",
        accent: "#EBBCBA", secondary: "#C4A7E7", success: "#9CCFD8",
        warning: "#F6C177", danger: "#EB6F92"
    )
    static let forest = ThemePalette(
        background: "#2D353B", surface: "#343F44", text: "#D3C6AA",
        accent: "#7FBBB3", secondary: "#D699B6", success: "#A7C080",
        warning: "#DBBC7F", danger: "#E67E80"
    )
    static let gruvbox = ThemePalette(
        background: "#282828", surface: "#3C3836", text: "#EBDBB2",
        accent: "#83A598", secondary: "#D3869B", success: "#B8BB26",
        warning: "#FABD2F", danger: "#FB4934"
    )
    static let tokyo = ThemePalette(
        background: "#1A1B26", surface: "#24283B", text: "#C0CAF5",
        accent: "#7AA2F7", secondary: "#BB9AF7", success: "#9ECE6A",
        warning: "#E0AF68", danger: "#F7768E"
    )

    var isValid: Bool {
        [background, surface, text, accent, secondary, success, warning, danger]
            .allSatisfy { ThemeRGB(hex: $0) != nil }
    }
}

struct ThemePreset: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let palette: ThemePalette
}

struct ThemeRGB {
    var r: Double
    var g: Double
    var b: Double

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        r = Double((v >> 16) & 0xFF) / 255
        g = Double((v >> 8) & 0xFF) / 255
        b = Double(v & 0xFF) / 255
    }

    var color: Color { Color(red: r, green: g, blue: b) }

    var hex: String {
        let rr = Int((min(max(r, 0), 1) * 255).rounded())
        let gg = Int((min(max(g, 0), 1) * 255).rounded())
        let bb = Int((min(max(b, 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", rr, gg, bb)
    }

    func mixed(with other: ThemeRGB, amount: Double) -> ThemeRGB {
        let t = min(max(amount, 0), 1)
        return ThemeRGB(
            r: r + (other.r - r) * t,
            g: g + (other.g - g) * t,
            b: b + (other.b - b) * t
        )
    }
}

extension Color {
    init(themeHex hex: String) {
        self = ThemeRGB(hex: hex)?.color ?? .gray
    }

    /// SwiftUI ColorPicker -> sRGB Hex（仅保存颜色值，不保存透明度）。
    static func themeHex(from color: Color) -> String? {
        let ui = UIColor(color)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if ui.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return ThemeRGB(r: Double(r), g: Double(g), b: Double(b)).hex
        }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let cg = ui.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil) ?? ui.cgColor
        guard let comps = cg.components else { return nil }
        if comps.count >= 3 {
            return ThemeRGB(r: Double(comps[0]), g: Double(comps[1]), b: Double(comps[2])).hex
        }
        if comps.count == 2 {
            return ThemeRGB(r: Double(comps[0]), g: Double(comps[0]), b: Double(comps[0])).hex
        }
        return nil
    }
}

/// 主题单例：预设与自定义色板写入 UserDefaults，重启后自动恢复。
final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()
    static let customID = "custom"

    @Published private(set) var presetID: String = "mocha"
    @Published private(set) var customPalette: ThemePalette = .mocha
    /// 每次颜色变化递增；根视图用它刷新所有使用 T.* 的页面。
    @Published private(set) var revision: Int = 0

    let presets: [ThemePreset] = [
        ThemePreset(id: "mocha", name: "月夜", subtitle: "Catppuccin Mocha", palette: .mocha),
        ThemePreset(id: "nord", name: "北境", subtitle: "Nord", palette: .nord),
        ThemePreset(id: "rose", name: "绯雾", subtitle: "Rosé Pine", palette: .rose),
        ThemePreset(id: "forest", name: "森屿", subtitle: "Everforest", palette: .forest),
        ThemePreset(id: "gruvbox", name: "暖阳", subtitle: "Gruvbox", palette: .gruvbox),
        ThemePreset(id: "tokyo", name: "夜航", subtitle: "Tokyo Night", palette: .tokyo)
    ]

    private let presetKey = "axiom.theme.preset"
    private let customKey = "axiom.theme.custom"

    var activePalette: ThemePalette {
        if presetID == Self.customID { return customPalette }
        return presets.first { $0.id == presetID }?.palette ?? .mocha
    }

    var activeName: String {
        if presetID == Self.customID { return "自定义" }
        return presets.first { $0.id == presetID }?.name ?? "月夜"
    }

    private init() {
        let d = UserDefaults.standard
        if let id = d.string(forKey: presetKey),
           id == Self.customID || presets.contains(where: { $0.id == id }) {
            presetID = id
        }
        if let data = d.data(forKey: customKey),
           let saved = try? JSONDecoder().decode(ThemePalette.self, from: data),
           saved.isValid {
            customPalette = saved
        }
    }

    func selectPreset(_ id: String) {
        guard id == Self.customID || presets.contains(where: { $0.id == id }) else { return }
        guard id != presetID else { return }
        presetID = id
        persist()
        revision += 1
    }

    func setCustomColor(_ role: ThemeColorRole, hex: String) {
        let normalized = hex.uppercased()
        guard ThemeRGB(hex: normalized) != nil else { return }
        customPalette[keyPath: role.keyPath] = normalized
        if presetID != Self.customID { presetID = Self.customID }
        persist()
        revision += 1
    }

    /// 在自定义编辑区载入某个预设的颜色作为起点。
    func loadPresetIntoCustom(_ preset: ThemePreset) {
        customPalette = preset.palette
        presetID = Self.customID
        persist()
        revision += 1
    }

    private func persist() {
        let d = UserDefaults.standard
        d.set(presetID, forKey: presetKey)
        if let data = try? JSONEncoder().encode(customPalette) {
            d.set(data, forKey: customKey)
        }
    }
}

// MARK: - 主题色

enum T {
    private static var p: ThemePalette { ThemeManager.shared.activePalette }

    private static func mix(_ a: String, _ b: String, _ t: Double) -> Color {
        guard let ca = ThemeRGB(hex: a), let cb = ThemeRGB(hex: b) else { return .gray }
        return ca.mixed(with: cb, amount: t).color
    }

    // 基础表面
    static var crust: Color { Color(themeHex: p.background) }
    static var mantle: Color { mix(p.background, p.surface, 0.54) }
    static var base: Color { Color(themeHex: p.surface) }
    static var surface0: Color { mix(p.surface, p.text, 0.11) }
    static var surface1: Color { mix(p.surface, p.text, 0.23) }
    static var surface2: Color { mix(p.surface, p.text, 0.34) }
    static var overlay0: Color { mix(p.text, p.background, 0.52) }
    static var overlay1: Color { mix(p.text, p.background, 0.43) }
    static var overlay2: Color { mix(p.text, p.background, 0.31) }
    static var subtext0: Color { mix(p.text, p.background, 0.21) }
    static var subtext1: Color { mix(p.text, p.background, 0.10) }
    static var text: Color { Color(themeHex: p.text) }

    // 强调色
    static var blue: Color { Color(themeHex: p.accent) }
    static var mauve: Color { Color(themeHex: p.secondary) }
    static var green: Color { Color(themeHex: p.success) }
    static var peach: Color { Color(themeHex: p.warning) }
    static var pink: Color { mix(p.danger, p.secondary, 0.55) }
    static var sky: Color { Color(themeHex: p.accent) }
    static var teal: Color { Color(themeHex: p.success) }
    static var yellow: Color { Color(themeHex: p.warning) }
    static var red: Color { Color(themeHex: p.danger) }

    // 语义别名：沿用旧调用点的名称
    static var bg: Color { crust }
    static var card: Color { base }
    static var line: Color { surface1 }
    static var dim: Color { subtext0 }
    static var faint: Color { overlay2 }
    static var cyan: Color { blue }
    static var violet: Color { mauve }
    static var mint: Color { green }
    static var amber: Color { peach }

}
